// Importa as notas de venda do Sankhya (somente leitura, CRUDServiceProvider.loadRecords) para otif.sk_nota,
// e o cadastro de veículos (placa -> parceiro) para otif.sk_veiculo.
// POST com header x-import-token. Corpo opcional: { "origem": "manual"|"agendada"|"carga_inicial", "desde": "2026-12-01", "ate": "2026-12-17" }
// Segredos: SANKHYA_USER, SANKHYA_PASS (opcional SANKHYA_URL). Endereço padrão em otif.config.sankhya_url.
import postgres from "npm:postgres@3.4.5";

const sql = postgres(Deno.env.get("SUPABASE_DB_URL")!, { prepare: false, max: 1 });
const LIMITE_MS = 110_000;
const SELF_URL = `${Deno.env.get("SUPABASE_URL")}/functions/v1/importar-sankhya`;
let BASE = "";

const json = (b: unknown, s = 200) => new Response(JSON.stringify(b, null, 2), { status: s, headers: { "Content-Type": "application/json; charset=utf-8" } });

async function sk(servico: string, body: unknown, sessao?: string) {
  let url = `${BASE}/mge/service.sbr?serviceName=${servico}&outputType=json`;
  const headers: Record<string, string> = { "Content-Type": "application/json" };
  if (sessao) { url += `&mgeSession=${sessao}`; headers.Cookie = `JSESSIONID=${sessao}`; }
  const r = await fetch(url, { method: "POST", headers, body: JSON.stringify(body), signal: AbortSignal.timeout(90_000) });
  const bytes = new Uint8Array(await r.arrayBuffer());
  let t: string;
  try { t = new TextDecoder("utf-8", { fatal: true }).decode(bytes); } catch { t = new TextDecoder("windows-1252").decode(bytes); }
  try { return JSON.parse(t); } catch { throw new Error(`Resposta inválida do Sankhya (${r.status}): ${t.slice(0, 200)}`); }
}

async function login() {
  const user = Deno.env.get("SANKHYA_USER"), pass = Deno.env.get("SANKHYA_PASS");
  if (!user || !pass) throw new Error("Cadastre SANKHYA_USER e SANKHYA_PASS.");
  const j = await sk("MobileLoginSP.login", { serviceName: "MobileLoginSP.login", requestBody: { NOMUSU: { $: user }, INTERNO: { $: pass }, KEEPCONNECTED: { $: "S" } } });
  if (j.status !== "1") throw new Error("Login no Sankhya falhou: " + (j.statusMessage ?? ""));
  return j.responseBody.jsessionid.$ as string;
}
const logout = (s: string) => sk("MobileLoginSP.logout", { serviceName: "MobileLoginSP.logout", status: "1" }, s).catch(() => {});

type Linha = Record<string, string>;
async function pagina(s: string, entidade: string, expr: string, params: { $: string; type: string }[], pag: number, campos: string, ordem: string) {
  const j = await sk("CRUDServiceProvider.loadRecords", {
    serviceName: "CRUDServiceProvider.loadRecords",
    requestBody: { dataSet: { rootEntity: entidade, includePresentationFields: "S", offsetPage: String(pag), orderByExpression: ordem,
      criteria: { expression: { $: expr }, parameter: params }, entity: { fieldset: { list: campos } } } },
  }, s);
  if (j.status !== "1") throw new Error(`Erro ao ler ${entidade}: ` + (j.statusMessage ?? ""));
  const ents = j.responseBody?.entities;
  if (!ents?.entity) return { linhas: [] as Linha[], mais: false };
  let meta = ents.metadata.fields.field; if (!Array.isArray(meta)) meta = [meta];
  let lista = ents.entity; if (!Array.isArray(lista)) lista = [lista];
  const nomes: string[] = meta.map((f: any) => f.name);
  const linhas = lista.map((e: any) => Object.fromEntries(nomes.map((n, i) => [n, e["f" + i]?.$ !== undefined ? String(e["f" + i].$) : ""])));
  return { linhas, mais: String(ents.hasMoreResult) === "true" };
}

const br = (d: string) => { const [a, m, dd] = d.split("-"); return `${dd}/${m}/${a}`; };
const data = (v?: string) => { const m = v?.match(/^(\d{2})\/(\d{2})\/(\d{4})/); return m ? `${m[3]}-${m[2]}-${m[1]}` : null; };
const dh = (v?: string) => { const d = data(v); if (!d) return null; const h = v!.match(/(\d{2}):(\d{2})(?::(\d{2}))?/); return `${d}T${h ? `${h[1]}:${h[2]}:${h[3] ?? "00"}` : "00:00:00"}-03:00`; };
const num = (v?: string) => (v === undefined || v === "" ? null : Number(v.replace(",", ".")));
const int = (v?: string) => { const n = num(v); return n === null || Number.isNaN(n) ? null : Math.trunc(n); };
const int0 = (v?: string) => { const n = int(v); return n ? n : null; };
const txt = (v?: string) => (v ? v.trim() || null : null);
const achar = (r: Linha, re: RegExp) => { const k = Object.keys(r).find((k) => re.test(k) && r[k] !== ""); return k ? r[k] : null; };

const CAMPOS_NOTA = ["NUNOTA","NUMNOTA","CODEMP","CODTIPOPER","STATUSNOTA","DTNEG","DTFATUR","VLRNOTA","CODPARC","AD_PERFIL",
  "AD_NROROMANEIO","AD_ROMANEIOTRANSB","AD_PONTOAPOIO","AD_IDROTA","PLACA","AD_PLACAENTREGA","AD_PLACATRANSB",
  "AD_PARCTRANSPREDESP","AD_CODPARCTRANSPREDESP","AD_DATAENTREGA","AD_DTENTREGAWMS","AD_PEDIDOENTREGUE","AD_CANHOTORECEBIDO",
  "AD_DHBAIXACANHOTO","AD_CODUSUCANHOTO","AD_TIPODEVOLUCAO","AD_MOTIVODEVOLUCAO","AD_ERPCFATPARCIAL",
  "AD_DTREGREENT","AD_DATAREENTREGA","AD_MOTIVOREENTREGA","AD_PLACAREENTREGA","AD_REENTREGA2","AD_PLACARENTREGAREENT","CODUFDESTINO"].join(",");

const nota = (r: Linha, imp: number) => ({
  nunota: int(r.NUNOTA), numnota: int(r.NUMNOTA), codemp: int(r.CODEMP), codtipoper: int(r.CODTIPOPER),
  desc_tipoper: achar(r, /TipoOpera.*_DESCROPER/i), statusnota: txt(r.STATUSNOTA), dt_neg: data(r.DTNEG), dt_fatur: dh(r.DTFATUR),
  vlr_nota: num(r.VLRNOTA), codparc: int(r.CODPARC), nome_parc: achar(r, /Parceiro_NOMEPARC/i), perfil: txt(r.AD_PERFIL),
  romaneio: int0(r.AD_NROROMANEIO), romaneio_transb: int0(r.AD_ROMANEIOTRANSB), ponto_apoio: txt(r.AD_PONTOAPOIO), id_rota: int0(r.AD_IDROTA),
  placa: txt(r.PLACA), placa_entrega: txt(r.AD_PLACAENTREGA), placa_transb: txt(r.AD_PLACATRANSB),
  transp_redesp: txt(r.AD_PARCTRANSPREDESP), codparc_transp_redesp: int0(r.AD_CODPARCTRANSPREDESP),
  dt_entrega: data(r.AD_DATAENTREGA), dt_entrega_wms: data(r.AD_DTENTREGAWMS), pedido_entregue: txt(r.AD_PEDIDOENTREGUE),
  canhoto_recebido: txt(r.AD_CANHOTORECEBIDO), dh_baixa_canhoto: dh(r.AD_DHBAIXACANHOTO), codusu_canhoto: int0(r.AD_CODUSUCANHOTO),
  tipo_devolucao: int0(r.AD_TIPODEVOLUCAO), motivo_devolucao: int0(r.AD_MOTIVODEVOLUCAO), fat_parcial: txt(r.AD_ERPCFATPARCIAL),
  dt_reg_reentrega: data(r.AD_DTREGREENT), dt_reentrega: data(r.AD_DATAREENTREGA), motivo_reentrega: int0(r.AD_MOTIVOREENTREGA),
  placa_reentrega: txt(r.AD_PLACAREENTREGA), dt_reentrega2: data(r.AD_REENTREGA2), placa_reentrega2: txt(r.AD_PLACARENTREGAREENT), uf_destino: int0(r.CODUFDESTINO),
  importacao_id: imp,
});

async function importarVeiculos(s: string) {
  let n = 0;
  for (let p = 0; ; p++) {
    const { linhas, mais } = await pagina(s, "Veiculo", "1 = 1", [], p, "CODVEICULO,PLACA,CODPARC,ATIVO", "this.CODVEICULO");
    const v = linhas.map((r) => ({ codveiculo: int(r.CODVEICULO), placa: txt(r.PLACA)?.replace(/[^A-Z0-9]/gi, "").toUpperCase() ?? null,
      codparc: int0(r.CODPARC), nome_parc: achar(r, /Parceiro_NOMEPARC/i), ativo: txt(r.ATIVO) })).filter((x) => x.codveiculo !== null);
    if (v.length) await sql`insert into otif.sk_veiculo ${sql(v)} on conflict (codveiculo) do update set placa = excluded.placa,
      codparc = excluded.codparc, nome_parc = excluded.nome_parc, ativo = excluded.ativo, atualizado_em = now()`;
    n += v.length;
    if (!mais || !linhas.length) break;
  }
  // Nome do parceiro (transportadora) de cada veículo
  const cods = (await sql`select distinct codparc from otif.sk_veiculo where codparc is not null`).map((r) => r.codparc);
  for (let i = 0; i < cods.length; i += 200) {
    const lote = cods.slice(i, i + 200);
    for (let p = 0; ; p++) {
      const { linhas, mais } = await pagina(s, "Parceiro", `this.CODPARC IN (${lote.join(",")})`, [], p, "CODPARC,NOMEPARC", "this.CODPARC");
      const v = linhas.map((r) => ({ codparc: int(r.CODPARC), nome: txt(r.NOMEPARC) })).filter((x) => x.codparc && x.nome);
      if (v.length) await sql`update otif.sk_veiculo s set nome_parc = x.nome from (select * from jsonb_to_recordset(${sql.json(v)}::jsonb)
        as t(codparc int, nome text)) x where s.codparc = x.codparc`;
      if (!mais || !linhas.length) break;
    }
  }
  return n;
}

async function gravar(conv: any[]) {
  if (conv.length) await sql`insert into otif.sk_nota ${sql(conv)} on conflict (nunota) do update set
          numnota = excluded.numnota, codemp = excluded.codemp, codtipoper = excluded.codtipoper, desc_tipoper = excluded.desc_tipoper,
          statusnota = excluded.statusnota, dt_neg = excluded.dt_neg, dt_fatur = excluded.dt_fatur, vlr_nota = excluded.vlr_nota,
          codparc = excluded.codparc, nome_parc = excluded.nome_parc, perfil = excluded.perfil, romaneio = excluded.romaneio,
          romaneio_transb = excluded.romaneio_transb, ponto_apoio = excluded.ponto_apoio, id_rota = excluded.id_rota, placa = excluded.placa,
          placa_entrega = excluded.placa_entrega, placa_transb = excluded.placa_transb, transp_redesp = excluded.transp_redesp,
          codparc_transp_redesp = excluded.codparc_transp_redesp, dt_entrega = excluded.dt_entrega, dt_entrega_wms = excluded.dt_entrega_wms,
          pedido_entregue = excluded.pedido_entregue, canhoto_recebido = excluded.canhoto_recebido, dh_baixa_canhoto = excluded.dh_baixa_canhoto,
          codusu_canhoto = excluded.codusu_canhoto, tipo_devolucao = excluded.tipo_devolucao, motivo_devolucao = excluded.motivo_devolucao,
          fat_parcial = excluded.fat_parcial, dt_reg_reentrega = excluded.dt_reg_reentrega,
          dt_reentrega = excluded.dt_reentrega, motivo_reentrega = excluded.motivo_reentrega, placa_reentrega = excluded.placa_reentrega,
          dt_reentrega2 = excluded.dt_reentrega2, placa_reentrega2 = excluded.placa_reentrega2, uf_destino = excluded.uf_destino, importacao_id = excluded.importacao_id, atualizado_em = now()`;
}

async function tratar(req: Request): Promise<Response> {
  if (req.method !== "POST") return json({ erro: "Use POST" }, 405);
  const token = req.headers.get("x-import-token") ?? "";
  const [{ ok }] = await sql`select otif.token_valido(${token}) as ok`;
  if (!ok) return json({ erro: "Token inválido" }, 401);
  const corpo = await req.json().catch(() => ({}));
  const [cfg] = await sql`select * from otif.config where id = 1`;
  BASE = Deno.env.get("SANKHYA_URL") ?? cfg.sankhya_url ?? "";
  if (!BASE) return json({ erro: "Configure otif.config.sankhya_url" }, 500);

  const hoje = new Date(Date.now() - 3 * 3600_000).toISOString().slice(0, 10);
  const ate: string = corpo.ate ?? hoje;
  const desde: string = corpo.desde ?? new Date(Date.parse(ate) - cfg.sk_dias_retroativos * 86400_000).toISOString().slice(0, 10);
  const origem = ["manual", "agendada", "carga_inicial"].includes(corpo.origem) ? corpo.origem : "manual";
  // Continuação antiga (sem "dia") é ignorada: a paginação agora é por dia
  if (corpo.pagina !== undefined && corpo.dia === undefined) return json({ ignorado: "continuação antiga" });
  let dia: string = corpo.dia ?? desde;
  let pag = Number(corpo.pagina ?? 0);
  const [imp] = await sql`insert into otif.importacao (fonte, origem, desde, ate) values ('sankhya', ${origem}, ${desde}, ${ate}) returning id`;
  const inicio = Date.now();
  let lidas = 0, veic = 0, s: string | null = null;
  try {
    s = await login();
    if (corpo.dia === undefined && corpo.veiculos !== false) veic = await importarVeiculos(s);
    const filtro = `this.CODEMP IN (${cfg.sk_empresas.join(",")}) AND this.TIPMOV = 'V' AND this.CODTIPOPER IN (${cfg.sk_tipos_venda.join(",")}) AND this.DTNEG = ?`;
    // Um dia por vez: a paginação do Sankhya fica lenta com páginas altas
    for (; dia <= ate; dia = new Date(Date.parse(dia) + 86400_000).toISOString().slice(0, 10), pag = 0) {
      const params = [{ $: br(dia), type: "D" }];
      for (; ; pag++) {
        if (Date.now() - inicio > LIMITE_MS) {
          const cont = fetch(SELF_URL, { method: "POST", headers: { "Content-Type": "application/json", "x-import-token": token },
            body: JSON.stringify({ ...corpo, desde, ate, dia, pagina: pag, origem, veiculos: false }) }).catch(() => {});
          // @ts-ignore EdgeRuntime existe no Supabase
          if (typeof EdgeRuntime !== "undefined") EdgeRuntime.waitUntil(cont);
          await sql`update otif.importacao set status = 'continua', finalizado_em = now(), notas = ${lidas}, veiculos = ${veic}, erro = ${"continua em " + dia + " página " + pag} where id = ${imp.id}`;
          return json({ importacao: imp.id, desde, ate, notas: lidas, continua_em: dia, pagina: pag });
        }
        const { linhas, mais } = await pagina(s, "CabecalhoNota", filtro, params, pag, CAMPOS_NOTA, "this.NUNOTA");
        const conv = linhas.map((l) => nota(l, imp.id)).filter((l) => l.nunota);
        await gravar(conv);
        lidas += conv.length;
        if (!mais || !linhas.length) break;
      }
    }
    // Notas mais antigas que a janela e ainda sem baixa: relê pelo NUNOTA (baixa pode chegar depois de 10 dias)
    let pend = 0;
    if (corpo.pendentes !== false) {
      // e também as que ainda não têm romaneio nem placa (ficam fora do OTIF até alguém lançar)
      const ids = (await sql`select nunota from otif.sk_nota where ((dt_entrega is null and tipo_devolucao is null)
          or (romaneio is null and coalesce(placa_entrega, '') = '' and coalesce(placa, '') = ''))
        and dt_neg < ${desde}::date and dt_neg >= ${desde}::date - 60 order by nunota`).map((r) => Number(r.nunota));
      for (let i = 0; i < ids.length && Date.now() - inicio < LIMITE_MS; i += 200) {
        const lote = ids.slice(i, i + 200);
        const f = `this.NUNOTA IN (${lote.join(",")})`;
        for (let p = 0; ; p++) {
          const { linhas, mais } = await pagina(s, "CabecalhoNota", f, [], p, CAMPOS_NOTA, "this.NUNOTA");
          const conv = linhas.map((l) => nota(l, imp.id)).filter((l) => l.nunota);
          await gravar(conv);
          pend += conv.length;
          if (!mais || !linhas.length) break;
        }
      }
    }
    await sql`update otif.importacao set status = 'ok', finalizado_em = now(), notas = ${lidas + pend}, veiculos = ${veic},
      erro = ${pend ? "pendentes relidas: " + pend : null} where id = ${imp.id}`;
    return json({ importacao: imp.id, desde, ate, notas: lidas, pendentes: pend, veiculos: veic, ms: Date.now() - inicio });
  } catch (e) {
    const msg = e instanceof Error ? e.message : String(e);
    await sql`update otif.importacao set status = 'erro', finalizado_em = now(), notas = ${lidas}, erro = ${msg} where id = ${imp.id}`;
    return json({ importacao: imp.id, erro: msg }, 500);
  } finally {
    if (s) await logout(s);
  }
}

Deno.serve((req) => tratar(req).catch((e) => json({ erro: e instanceof Error ? e.message : String(e) }, 500)));
