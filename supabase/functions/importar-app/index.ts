// Importa os CSVs do Portal de Entregas (app de monitoramento) para o schema otif.
// SOMENTE LEITURA: a função só faz login e baixa os dois CSVs. Nenhum outro endereço do portal é chamado.
// POST com header x-import-token. Corpo opcional: { "origem": "manual"|"agendada"|"ping", "desde": "2026-12-01", "ate": "2026-12-17" }
// Segredos: PORTAL_USER, PORTAL_PASS. Endereço do portal: otif.config.portal_url (fora do código).
// Atenção: o portal responde 504 para períodos maiores que ~1 mês; faça cargas em janelas menores.
import postgres from "npm:postgres@3.4.5";

let BASE = "";
const sql = postgres(Deno.env.get("SUPABASE_DB_URL")!, { prepare: false, max: 1 });

// Trava: únicos caminhos que a função pode chamar no portal
const PERMITIDOS: Record<string, string> = { "/login": "POST", "/entregas/csv": "GET", "/ocorrencias/csv": "GET" };

const json = (b: unknown, s = 200) => new Response(JSON.stringify(b, null, 2), { status: s, headers: { "Content-Type": "application/json; charset=utf-8" } });

async function portal(caminho: string, metodo: string, opts: { cookie?: string; query?: Record<string, string>; form?: Record<string, string> } = {}) {
  if (PERMITIDOS[caminho] !== metodo) throw new Error(`Bloqueado: ${metodo} ${caminho} não é permitido`);
  const url = new URL(BASE + caminho);
  for (const [k, v] of Object.entries(opts.query ?? {})) url.searchParams.set(k, v);
  const headers: Record<string, string> = {};
  if (opts.cookie) headers.Cookie = opts.cookie;
  let body: string | undefined;
  if (opts.form) { headers["Content-Type"] = "application/x-www-form-urlencoded"; body = new URLSearchParams(opts.form).toString(); }
  return await fetch(url, { method: metodo, headers, body, redirect: "manual", signal: AbortSignal.timeout(90_000) });
}

function juntarCookies(resp: Response, atual = ""): string {
  const mapa = new Map<string, string>();
  for (const p of atual.split(";").map((s) => s.trim()).filter(Boolean)) { const i = p.indexOf("="); mapa.set(p.slice(0, i), p.slice(i + 1)); }
  // @ts-ignore getSetCookie existe no Deno
  const lista: string[] = resp.headers.getSetCookie?.() ?? [];
  for (const c of lista) { const par = c.split(";")[0]; const i = par.indexOf("="); if (i > 0) mapa.set(par.slice(0, i).trim(), par.slice(i + 1).trim()); }
  return [...mapa].map(([k, v]) => `${k}=${v}`).join("; ");
}

async function login(): Promise<string> {
  const usuario = Deno.env.get("PORTAL_USER"), senha = Deno.env.get("PORTAL_PASS");
  if (!usuario || !senha) throw new Error("Cadastre os segredos PORTAL_USER e PORTAL_PASS.");
  const r = await portal("/login", "POST", { form: { usuario, senha } });
  await r.body?.cancel();
  const cookie = juntarCookies(r);
  const destino = r.headers.get("location") ?? "";
  if (!cookie || /login/i.test(destino) || r.status === 200) throw new Error(`Login no portal falhou (HTTP ${r.status}${destino ? ", foi para " + destino : ""})`);
  return cookie;
}

async function baixarCsv(caminho: string, cookie: string, desde: string, ate: string): Promise<string> {
  const r = await portal(caminho, "GET", { cookie, query: { data_inicial: desde, data_final: ate } });
  if (r.status !== 200) { await r.body?.cancel(); throw new Error(`${caminho}: HTTP ${r.status}${r.headers.get("location") ? " (sessão recusada)" : ""}`); }
  const bytes = new Uint8Array(await r.arrayBuffer());
  let t: string;
  try { t = new TextDecoder("utf-8", { fatal: true }).decode(bytes); } catch { t = new TextDecoder("windows-1252").decode(bytes); }
  if (/<html/i.test(t.slice(0, 500))) throw new Error(`${caminho}: veio uma página em vez do CSV (sessão expirada?)`);
  return t.replace(/^\uFEFF/, "");
}

// ---------- CSV ----------
function parseCsv(t: string, sep = ";"): string[][] {
  const linhas: string[][] = []; let campo = "", linha: string[] = [], aspas = false;
  for (let i = 0; i < t.length; i++) {
    const c = t[i];
    if (aspas) { if (c === '"') { if (t[i + 1] === '"') { campo += '"'; i++; } else aspas = false; } else campo += c; }
    else if (c === '"') aspas = true;
    else if (c === sep) { linha.push(campo); campo = ""; }
    else if (c === "\n") { linha.push(campo.replace(/\r$/, "")); linhas.push(linha); linha = []; campo = ""; }
    else campo += c;
  }
  if (campo || linha.length) { linha.push(campo.replace(/\r$/, "")); linhas.push(linha); }
  return linhas.filter((l) => l.some((c) => c.trim() !== ""));
}
const norm = (s: string) => s.normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase().replace(/[^a-z0-9%]+/g, " ").trim();
function objetos(t: string) {
  const [cab, ...resto] = parseCsv(t);
  const k = (cab ?? []).map(norm);
  return { colunas: k, linhas: resto.map((l) => Object.fromEntries(k.map((n, i) => [n, (l[i] ?? "").trim()]))) };
}
const txt = (v?: string) => (v ? v : null);
const num = (v?: string) => { if (!v) return null; const n = Number(v.replace(/[%\s]/g, "").replace(/\./g, "").replace(",", ".")); return Number.isFinite(n) ? n : null; };
const int = (v?: string) => { const n = num(v); return n === null ? null : Math.trunc(n); };
const dataBr = (v?: string) => { const m = v?.match(/(\d{2})\/(\d{2})\/(\d{4})/); return m ? `${m[3]}-${m[2]}-${m[1]}` : null; };
const pega = (o: Record<string, string>, ...nomes: string[]) => { for (const n of nomes) if (o[n] !== undefined) return o[n]; return undefined; };

function romaneios(t: string) {
  return objetos(t).linhas.map((o) => ({
    romaneio: int(o["romaneio"]), data: dataBr(o["data"]), motorista: txt(o["motorista"]), placa: txt(o["placa"]),
    ponto_apoio: txt(o["ponto de apoio"]), transportadora: txt(o["transportadora"]), rota: txt(o["rota"]),
    entregas: int(o["entregas"]), pendentes: int(o["pendentes"]), pct_concluido: num(pega(o, "% concluido", "concluido")),
    volumes_conferidos: int(o["volumes conferidos"]), volumes_total: int(o["volumes total"]),
  })).filter((r) => r.romaneio && r.data);
}
function ocorrencias(t: string) {
  const { colunas, linhas } = objetos(t);
  return {
    colunas,
    linhas: linhas.map((o) => ({
      data: dataBr(o["data"]), romaneio: int(o["romaneio"]), placa: txt(o["placa"]), motorista: txt(o["motorista"]),
      ponto_apoio: txt(o["ponto de apoio"]), transportadora: txt(o["transportadora"]), rota: txt(o["rota"]),
      nfe: int(pega(o, "nfe", "nf", "nota fiscal")), tipo: txt(o["tipo"]), item: txt(pega(o, "item ou produto reportado", "item", "produto")),
      unidade: txt(pega(o, "un", "unidade")), qtd: num(pega(o, "qtd", "quantidade")), ocorrencia: txt(o["ocorrencia"]),
    })).filter((r) => r.data),
  };
}

async function tratar(req: Request): Promise<Response> {
  if (req.method !== "POST") return json({ erro: "Use POST" }, 405);
  const [{ ok }] = await sql`select otif.token_valido(${req.headers.get("x-import-token") ?? ""}) as ok`;
  if (!ok) return json({ erro: "Token inválido" }, 401);
  const corpo = await req.json().catch(() => ({}));
  const [cfg] = await sql`select * from otif.config where id = 1`;
  BASE = Deno.env.get("PORTAL_URL") ?? cfg.portal_url ?? "";
  if (!BASE) return json({ erro: "Configure otif.config.portal_url" }, 500);

  if (corpo.origem === "ping") {
    const t0 = Date.now();
    try { const cookie = await login(); return json({ portal_acessivel: true, login_ok: !!cookie, ms: Date.now() - t0 }); }
    catch (e) { return json({ portal_acessivel: false, erro: String(e), ms: Date.now() - t0 }, 502); }
  }

  const hoje = new Date(Date.now() - 3 * 3600_000).toISOString().slice(0, 10);
  const ate: string = corpo.ate ?? hoje;
  const desde: string = corpo.desde ?? new Date(Date.parse(ate) - cfg.app_dias_retroativos * 86400_000).toISOString().slice(0, 10);
  const origem = ["manual", "agendada", "carga_inicial"].includes(corpo.origem) ? corpo.origem : "manual";
  const [imp] = await sql`insert into otif.importacao (fonte, origem, desde, ate) values ('app', ${origem}, ${desde}, ${ate}) returning id`;
  try {
    const cookie = await login();
    const rom = romaneios(await baixarCsv("/entregas/csv", cookie, desde, ate));
    const oc = ocorrencias(await baixarCsv("/ocorrencias/csv", cookie, desde, ate));
    await sql.begin(async (tx) => {
      for (let i = 0; i < rom.length; i += 500) {
        const lote = rom.slice(i, i + 500).map((r) => ({ ...r, importacao_id: imp.id }));
        await tx`insert into otif.app_romaneio ${tx(lote)} on conflict (romaneio) do update set
          data = excluded.data, motorista = excluded.motorista, placa = excluded.placa, ponto_apoio = excluded.ponto_apoio,
          transportadora = excluded.transportadora, rota = excluded.rota, entregas = excluded.entregas, pendentes = excluded.pendentes,
          pct_concluido = excluded.pct_concluido, volumes_conferidos = excluded.volumes_conferidos, volumes_total = excluded.volumes_total,
          importacao_id = excluded.importacao_id, atualizado_em = now()`;
      }
      await tx`delete from otif.app_ocorrencia where data between ${desde} and ${ate}`;
      for (let i = 0; i < oc.linhas.length; i += 500) {
        const lote = oc.linhas.slice(i, i + 500).map((r) => ({ ...r, importacao_id: imp.id }));
        await tx`insert into otif.app_ocorrencia ${tx(lote)}`;
      }
    });
    await sql`update otif.importacao set status = 'ok', finalizado_em = now(), romaneios = ${rom.length}, ocorrencias = ${oc.linhas.length} where id = ${imp.id}`;
    return json({ importacao: imp.id, desde, ate, romaneios: rom.length, ocorrencias: oc.linhas.length, colunas_ocorrencias: oc.colunas });
  } catch (e) {
    const msg = e instanceof Error ? e.message : String(e);
    await sql`update otif.importacao set status = 'erro', finalizado_em = now(), erro = ${msg} where id = ${imp.id}`;
    return json({ importacao: imp.id, erro: msg }, 500);
  }
}

Deno.serve((req) => tratar(req).catch((e) => json({ erro: e instanceof Error ? e.message : String(e) }, 500)));
