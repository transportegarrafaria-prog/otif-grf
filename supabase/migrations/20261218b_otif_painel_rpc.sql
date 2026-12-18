-- Reentrega: otif.sk_nota.dt_reentrega (TGFCAB.AD_DATAREENTREGA) e motivo em otif.motivo_reentrega (lista fixa do campo AD_MOTIVOREENTREGA)
-- Painel lê do Supabase: lista de acesso + consultas (só usuários autenticados e liberados)
alter table otif.config add column if not exists portal_url text, add column if not exists sankhya_url text,
  add column if not exists sk_empresas int[], add column if not exists sk_tipos_venda int[], add column if not exists sk_dias_retroativos int;

create table if not exists otif.usuario (email text primary key, criado_em timestamptz default now());
alter table otif.usuario enable row level security;

CREATE OR REPLACE FUNCTION otif.exigir_acesso() RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $function$
begin
  if not exists (select 1 from otif.usuario u where lower(u.email) = lower(coalesce(auth.jwt()->>'email',''))) then
    raise exception 'Usuário sem acesso ao painel OTIF' using errcode = '42501';
  end if;
end $function$;

CREATE OR REPLACE FUNCTION otif.otif_painel_dados(desde date, ate date) RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $function$
with mot as (
  -- transportadora/placa mais usada por motorista no app (sem RKS, sem "não definido", sem GRF)
  select distinct on (motorista) motorista, transportadora, placa
  from (
    select a.motorista, a.transportadora, upper(regexp_replace(a.placa,'[^A-Za-z0-9]','','g')) placa, count(*) c
    from otif.app_romaneio a
    where a.motorista is not null and a.data >= desde - 120 and a.data <= ate + 30
      and a.placa !~* '^RKS' and a.transportadora is not null
      and a.transportadora not ilike '%nao definido%' and a.transportadora not ilike 'GRF DISTRIBUICAO%'
    group by 1,2,3
  ) x order by motorista, c desc
),
vei as (
  select distinct on (placa) placa, nome_parc from otif.sk_veiculo where placa is not null
  order by placa, (ativo = 'S') desc, atualizado_em desc
),
n as (
  select s.*, (s.dt_fatur at time zone 'America/Sao_Paulo')::date fat,
    upper(regexp_replace(coalesce(s.placa_entrega,''),'[^A-Za-z0-9]','','g')) pe,
    a.motorista, a.rota app_rota, nullif(a.transportadora,'** Nao definido **') app_transp, a.pendentes app_pendentes, mr.descricao motivo_reent_desc
  from otif.sk_nota s left join otif.app_romaneio a on a.romaneio = s.romaneio
  left join otif.motivo_reentrega mr on mr.codigo = s.motivo_reentrega
  where s.dt_neg between desde and ate
),
r as (
  select n.*,
    (n.pe = '' or n.pe ~ '^RKS') and m.motorista is not null as usa_motorista,
    m.transportadora mot_transp, m.placa mot_placa, v.nome_parc vei_transp,
    n.fat + case extract(dow from n.fat)::int when 5 then 3 when 6 then 2 else 1 end as prazo
  from n left join mot m on m.motorista = n.motorista left join vei v on v.placa = n.pe
)
select coalesce(jsonb_agg(jsonb_build_object(
  'EMPRESA', codemp, 'NUNOTA', nunota, 'NUMNOTA', numnota,
  'FATURAMENTO', to_char(dt_fatur at time zone 'America/Sao_Paulo','DD/MM/YYYY HH24:MI'),
  'ENTREGA', to_char(dt_entrega,'DD/MM/YYYY'), 'REENTREGA', to_char(dt_reentrega,'DD/MM/YYYY'),
  'MOTIVO REENTREGA', case when motivo_reentrega is not null then motivo_reentrega || ' - ' || coalesce(motivo_reent_desc,'?') end,
  'ANALISE REENTREGA', case when dt_reentrega is not null then 'Teve Reentrega' else 'OK' end,
  'RESUMO EVENTOS', nullif(concat_ws('; ',
    case when dt_entrega > prazo then 'Atraso na entrega' end,
    case when dt_reentrega is not null then 'Reentrega' || coalesce(' (' || motivo_reent_desc || ')', '') end,
    case when tipo_devolucao is not null then 'Devolução' end), ''),
  'REGISTRO REENTREGA', to_char(dt_reg_reentrega,'DD/MM/YYYY'), 'PLACA REENTREGA', placa_reentrega, 'TIPO DEVOLUCAO', tipo_devolucao,
  'RESULT OTIF', case when dt_entrega is not null and tipo_devolucao is null and dt_reentrega is null and dt_entrega <= prazo then 1 else 0 end,
  'TRANSPORTADORA ENTREGA', case when usa_motorista then mot_transp else coalesce(app_transp, vei_transp) end,
  'PLACA ENTREGA', case when usa_motorista then mot_placa else nullif(pe,'') end,
  'TRANSPORTADORA REDESPACHO', transp_redesp, 'PLACA REDESPACHO', placa_transb,
  'ROMANEIO', romaneio, 'PONTO APOIO', ponto_apoio, 'ROTA WMS', app_rota,
  'NOMEPARC', nome_parc, 'CODPARC', codparc, 'MOTORISTA APP', motorista,
  'FONTE TRANSPORTADORA', case when usa_motorista then 'Motorista do app (Sankhya: ' || coalesce(nullif(pe,''),'sem placa') || ')'
    when app_transp is not null then 'Romaneio (Sankhya/app)' when vei_transp is not null then 'Placa no cadastro de veículos' else 'Sem transportadora' end,
  'BAIXA APP', case when app_pendentes is null then 'Sem romaneio no app' when motorista is null then 'Sem motorista no app' else 'App' end,
  'BAIXA CANHOTO', to_char(dh_baixa_canhoto at time zone 'America/Sao_Paulo','DD/MM/YYYY HH24:MI')
)), '[]'::jsonb) from r
$function$;


CREATE OR REPLACE FUNCTION public.otif_painel(desde date, ate date) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $function$
begin
  perform otif.exigir_acesso();
  if ate - desde > 92 then raise exception 'Período máximo: 3 meses'; end if;
  return otif.otif_painel_dados(desde, ate);
end $function$;

CREATE OR REPLACE FUNCTION public.otif_app_romaneios(desde date, ate date) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $function$
begin
  perform otif.exigir_acesso();
  return (select coalesce(jsonb_agg(to_jsonb(a) - 'importacao_id' - 'atualizado_em'), '[]'::jsonb) from otif.app_romaneio a where a.data between desde and ate);
end $function$;

CREATE OR REPLACE FUNCTION public.otif_status() RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $function$
begin
  perform otif.exigir_acesso();
  return jsonb_build_object(
    'sankhya', (select max(finalizado_em) from otif.importacao where fonte='sankhya' and status='ok'),
    'app', (select max(finalizado_em) from otif.importacao where fonte='app' and status='ok'),
    'notas_min', (select min(dt_neg) from otif.sk_nota), 'notas_max', (select max(dt_neg) from otif.sk_nota));
end $function$;

revoke all on function otif.otif_painel_dados(date,date), public.otif_painel(date,date), public.otif_app_romaneios(date,date), public.otif_status() from public, anon;
grant execute on function public.otif_painel(date,date), public.otif_app_romaneios(date,date), public.otif_status() to authenticated;
-- Liberar alguém: insert into otif.usuario(email) values ('email@empresa');

-- Reentrega (18/12): colunas novas em otif.sk_nota e lista de motivos
alter table otif.sk_nota add column if not exists dt_reg_reentrega date, add column if not exists dt_reentrega date,
  add column if not exists motivo_reentrega int, add column if not exists placa_reentrega text, add column if not exists dt_reentrega2 date,
  add column if not exists placa_reentrega2 text;
create table if not exists otif.motivo_reentrega (codigo int primary key, descricao text not null);
alter table otif.motivo_reentrega enable row level security;
-- Códigos 1–33 conforme a lista do campo AD_MOTIVOREENTREGA (carregados direto no banco em 18/12/2026)

-- 18/12 (decisão do Deivid): painel sem login, acesso pelo link
CREATE OR REPLACE FUNCTION otif.exigir_acesso() RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $function$
begin
  return;
end $function$;
grant execute on function public.otif_painel(date,date), public.otif_app_romaneios(date,date), public.otif_status() to anon;


-- 18/12: formato compacto {c: colunas, r: linhas} (resposta ~60% menor); painel busca por mês
CREATE OR REPLACE FUNCTION otif.otif_painel_dados(desde date, ate date) RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $function$
with mot as (
  -- transportadora/placa mais usada por motorista no app (sem RKS, sem "não definido", sem GRF)
  select distinct on (motorista) motorista, transportadora, placa
  from (
    select a.motorista, a.transportadora, upper(regexp_replace(a.placa,'[^A-Za-z0-9]','','g')) placa, count(*) c
    from otif.app_romaneio a
    where a.motorista is not null and a.data >= desde - 120 and a.data <= ate + 30
      and a.placa !~* '^RKS' and a.transportadora is not null
      and a.transportadora not ilike '%nao definido%' and a.transportadora not ilike 'GRF DISTRIBUICAO%'
    group by 1,2,3
  ) x order by motorista, c desc
),
vei as (
  select distinct on (placa) placa, nome_parc from otif.sk_veiculo where placa is not null
  order by placa, (ativo = 'S') desc, atualizado_em desc
),
n as (
  select s.*, (s.dt_fatur at time zone 'America/Sao_Paulo')::date fat,
    upper(regexp_replace(coalesce(s.placa_entrega,''),'[^A-Za-z0-9]','','g')) pe,
    a.motorista, a.rota app_rota, nullif(a.transportadora,'** Nao definido **') app_transp, a.pendentes app_pendentes, mr.descricao motivo_reent_desc
  from otif.sk_nota s left join otif.app_romaneio a on a.romaneio = s.romaneio
  left join otif.motivo_reentrega mr on mr.codigo = s.motivo_reentrega
  where s.dt_neg between desde and ate
),
r as (
  select n.*,
    (n.pe = '' or n.pe ~ '^RKS') and m.motorista is not null as usa_motorista,
    m.transportadora mot_transp, m.placa mot_placa, v.nome_parc vei_transp,
    n.fat + case extract(dow from n.fat)::int when 5 then 3 when 6 then 2 else 1 end as prazo
  from n left join mot m on m.motorista = n.motorista left join vei v on v.placa = n.pe
)
select jsonb_build_object('c', jsonb_build_array('EMPRESA', 'NUNOTA', 'NUMNOTA', 'FATURAMENTO', 'ENTREGA', 'REENTREGA', 'MOTIVO REENTREGA', 'ANALISE REENTREGA', 'RESUMO EVENTOS', 'REGISTRO REENTREGA', 'PLACA REENTREGA', 'TIPO DEVOLUCAO', 'RESULT OTIF', 'TRANSPORTADORA ENTREGA', 'PLACA ENTREGA', 'TRANSPORTADORA REDESPACHO', 'PLACA REDESPACHO', 'ROMANEIO', 'PONTO APOIO', 'ROTA WMS', 'NOMEPARC', 'CODPARC', 'MOTORISTA APP', 'FONTE TRANSPORTADORA', 'BAIXA APP', 'BAIXA CANHOTO'),
  'r', coalesce(jsonb_agg(jsonb_build_array(
  codemp,
  nunota,
  numnota,
  to_char(dt_fatur at time zone 'America/Sao_Paulo','DD/MM/YYYY HH24:MI'),
  to_char(dt_entrega,'DD/MM/YYYY'),
  to_char(dt_reentrega,'DD/MM/YYYY'),
  case when motivo_reentrega is not null then motivo_reentrega || ' - ' || coalesce(motivo_reent_desc,'?') end,
  case when dt_reentrega is not null then 'Teve Reentrega' else 'OK' end,
  nullif(concat_ws('; ',
    case when dt_entrega > prazo then 'Atraso na entrega' end,
    case when dt_reentrega is not null then 'Reentrega' || coalesce(' (' || motivo_reent_desc || ')', '') end,
    case when tipo_devolucao is not null then 'Devolução' end), ''),
  to_char(dt_reg_reentrega,'DD/MM/YYYY'),
  placa_reentrega,
  tipo_devolucao,
  case when dt_entrega is not null and tipo_devolucao is null and dt_reentrega is null and dt_entrega <= prazo then 1 else 0 end,
  case when usa_motorista then mot_transp else coalesce(app_transp, vei_transp) end,
  case when usa_motorista then mot_placa else nullif(pe,'') end,
  transp_redesp,
  placa_transb,
  romaneio,
  ponto_apoio,
  app_rota,
  nome_parc,
  codparc,
  motorista,
  case when usa_motorista then 'Motorista do app (Sankhya: ' || coalesce(nullif(pe,''),'sem placa') || ')'
    when app_transp is not null then 'Romaneio (Sankhya/app)' when vei_transp is not null then 'Placa no cadastro de veículos' else 'Sem transportadora' end,
  case when app_pendentes is null then 'Sem romaneio no app' when motorista is null then 'Sem motorista no app' else 'App' end,
  to_char(dh_baixa_canhoto at time zone 'America/Sao_Paulo','DD/MM/YYYY HH24:MI')
)), '[]'::jsonb)) from r
$function$;
alter role anon set statement_timeout = '30s';

-- 18/12: OTIF pré-calculado em otif.painel_linha (atualizado por cron 07:30 BRT, últimos 60 dias); RPC devolve json montado por string_agg (rápido)
CREATE OR REPLACE FUNCTION otif.painel_calc(desde date, ate date) RETURNS TABLE(nunota bigint, dt_neg date, linha jsonb) LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $function$
with mot as (
  -- transportadora/placa mais usada por motorista no app (sem RKS, sem "não definido", sem GRF)
  select distinct on (motorista) motorista, transportadora, placa
  from (
    select a.motorista, a.transportadora, upper(regexp_replace(a.placa,'[^A-Za-z0-9]','','g')) placa, count(*) c
    from otif.app_romaneio a
    where a.motorista is not null and a.data >= desde - 120 and a.data <= ate + 30
      and a.placa !~* '^RKS' and a.transportadora is not null
      and a.transportadora not ilike '%nao definido%' and a.transportadora not ilike 'GRF DISTRIBUICAO%'
    group by 1,2,3
  ) x order by motorista, c desc
),
vei as (
  select distinct on (placa) placa, nome_parc from otif.sk_veiculo where placa is not null
  order by placa, (ativo = 'S') desc, atualizado_em desc
),
n as (
  select s.*, (s.dt_fatur at time zone 'America/Sao_Paulo')::date fat,
    upper(regexp_replace(coalesce(s.placa_entrega,''),'[^A-Za-z0-9]','','g')) pe,
    a.motorista, a.rota app_rota, nullif(a.transportadora,'** Nao definido **') app_transp, a.pendentes app_pendentes, mr.descricao motivo_reent_desc
  from otif.sk_nota s left join otif.app_romaneio a on a.romaneio = s.romaneio
  left join otif.motivo_reentrega mr on mr.codigo = s.motivo_reentrega
  where s.dt_neg between desde and ate
),
r as (
  select n.*,
    (n.pe = '' or n.pe ~ '^RKS') and m.motorista is not null as usa_motorista,
    m.transportadora mot_transp, m.placa mot_placa, v.nome_parc vei_transp,
    n.fat + case extract(dow from n.fat)::int when 5 then 3 when 6 then 2 else 1 end as prazo
  from n left join mot m on m.motorista = n.motorista left join vei v on v.placa = n.pe
)
select r.nunota::bigint, r.dt_neg, jsonb_build_array(
  codemp,
  nunota,
  numnota,
  to_char(dt_fatur at time zone 'America/Sao_Paulo','DD/MM/YYYY HH24:MI'),
  to_char(dt_entrega,'DD/MM/YYYY'),
  to_char(dt_reentrega,'DD/MM/YYYY'),
  case when motivo_reentrega is not null then motivo_reentrega || ' - ' || coalesce(motivo_reent_desc,'?') end,
  case when dt_reentrega is not null then 'Teve Reentrega' else 'OK' end,
  nullif(concat_ws('; ',
    case when dt_entrega > prazo then 'Atraso na entrega' end,
    case when dt_reentrega is not null then 'Reentrega' || coalesce(' (' || motivo_reent_desc || ')', '') end,
    case when tipo_devolucao is not null then 'Devolução' end), ''),
  to_char(dt_reg_reentrega,'DD/MM/YYYY'),
  placa_reentrega,
  tipo_devolucao,
  case when dt_entrega is not null and tipo_devolucao is null and dt_reentrega is null and dt_entrega <= prazo then 1 else 0 end,
  case when usa_motorista then mot_transp else coalesce(app_transp, vei_transp) end,
  case when usa_motorista then mot_placa else nullif(pe,'') end,
  transp_redesp,
  placa_transb,
  romaneio,
  ponto_apoio,
  app_rota,
  nome_parc,
  codparc,
  motorista,
  case when usa_motorista then 'Motorista do app (Sankhya: ' || coalesce(nullif(pe,''),'sem placa') || ')'
    when app_transp is not null then 'Romaneio (Sankhya/app)' when vei_transp is not null then 'Placa no cadastro de veículos' else 'Sem transportadora' end,
  case when app_pendentes is null then 'Sem romaneio no app' when motorista is null then 'Sem motorista no app' else 'App' end,
  to_char(dh_baixa_canhoto at time zone 'America/Sao_Paulo','DD/MM/YYYY HH24:MI')
) from r
$function$;
create table if not exists otif.painel_linha (nunota bigint primary key, dt_neg date not null, linha jsonb not null, atualizado_em timestamptz default now());
create index if not exists painel_linha_dt_neg_idx on otif.painel_linha (dt_neg);
alter table otif.painel_linha enable row level security;
CREATE OR REPLACE FUNCTION otif.atualizar_painel(desde date, ate date) RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
declare n int;
begin
  delete from otif.painel_linha p where p.dt_neg between desde and ate;
  insert into otif.painel_linha (nunota, dt_neg, linha) select c.nunota, c.dt_neg, c.linha from otif.painel_calc(desde, ate) c
    on conflict (nunota) do update set dt_neg = excluded.dt_neg, linha = excluded.linha, atualizado_em = now();
  get diagnostics n = row_count;
  return n;
end $function$;
revoke all on function otif.atualizar_painel(date,date), otif.painel_calc(date,date) from public, anon, authenticated;
drop function if exists public.otif_painel(date,date);
drop function if exists otif.otif_painel_dados(date,date);
CREATE FUNCTION otif.otif_painel_dados(desde date, ate date) RETURNS json LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $function$
select ('{"c":["EMPRESA","NUNOTA","NUMNOTA","FATURAMENTO","ENTREGA","REENTREGA","MOTIVO REENTREGA","ANALISE REENTREGA","RESUMO EVENTOS","REGISTRO REENTREGA","PLACA REENTREGA","TIPO DEVOLUCAO","RESULT OTIF","TRANSPORTADORA ENTREGA","PLACA ENTREGA","TRANSPORTADORA REDESPACHO","PLACA REDESPACHO","ROMANEIO","PONTO APOIO","ROTA WMS","NOMEPARC","CODPARC","MOTORISTA APP","FONTE TRANSPORTADORA","BAIXA APP","BAIXA CANHOTO"],"r":['
  || coalesce((select string_agg(p.linha::text, ',') from otif.painel_linha p where p.dt_neg between desde and ate), '') || ']}')::json
$function$;
CREATE FUNCTION public.otif_painel(desde date, ate date) RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $function$
begin
  perform otif.exigir_acesso();
  if ate - desde > 400 then raise exception 'Período máximo: 13 meses'; end if;
  return otif.otif_painel_dados(desde, ate);
end $function$;
revoke all on function otif.otif_painel_dados(date,date), public.otif_painel(date,date) from public;
grant execute on function public.otif_painel(date,date) to anon, authenticated;
-- select cron.schedule('otif-atualizar-painel-diario', '30 10 * * *', $$select otif.atualizar_painel((now() at time zone 'America/Sao_Paulo')::date - 60, (now() at time zone 'America/Sao_Paulo')::date)$$);
-- 18/12 (auditoria): painel_calc completa Transportadora Redespacho pela placa de transbordo no cadastro de veículos
--   (v2 = vei por placa_transb; saída coalesce(transp_redesp, v2.nome_parc)) e tira VENDA A ORDEM (971) sem romaneio.
-- 18/12: painel_calc ganha coluna OCORRENCIA APP (ocorrências de Cabeçalho do app por NF+romaneio, via lateral em otif.app_ocorrencia)
-- 18/12: OTIF só RJ (Deivid): sk_nota.uf_destino (CODUFDESTINO); painel_calc filtra coalesce(uf_destino,7)=7.
alter table otif.sk_nota add column if not exists uf_destino int;
-- 18/12: otif.retomar_sankhya() (cron */5): retoma cadeia de importação parada e atualiza painel_linha quando uma recarga longa termina.
