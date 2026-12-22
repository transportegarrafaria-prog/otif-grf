-- 22/12/2026 — Regras novas do OTIF (decididas pelo Deivid em 22/12):
--  * app fora do cálculo: a transportadora não vem mais do motorista do app; ocorrência do app sai do OTIF
--    (o app continua só na aba de uso e adesão). Placa RKS fica como veio e o painel desconsidera a nota.
--  * nome de agregado de SP no romaneio (cadastro errado no banco do RJ) → transportadora dona da placa no cadastro de veículos.
--  * atraso tem um motivo só: "Atraso".
create table if not exists otif.transp_ignorar (padrao text primary key, obs text);
alter table otif.transp_ignorar enable row level security;
insert into otif.transp_ignorar (padrao, obs) values
  ('GRF DISTRIBUICAO', 'agregado de SP no romaneio'), ('FERREIRA & PIMENTA', 'agregado de SP no romaneio'),
  ('WELLINGTON MUNIZ', 'agregado de SP no romaneio'), ('MARCO ANTONIO', 'agregado de SP no romaneio'),
  ('ROGERIO MENDES', 'agregado de SP no romaneio'), ('VANTUIL', 'agregado de SP no romaneio'),
  ('ROBSON SIEVERS', 'agregado de SP no romaneio')
on conflict do nothing;

create or replace function otif.painel_calc(desde date, ate date)
 returns table(nunota bigint, dt_neg date, linha jsonb)
 language sql stable security definer set search_path to ''
as $function$
with ign as (select padrao from otif.transp_ignorar),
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
  where s.dt_neg between desde and ate and not (s.codtipoper = 971 and s.romaneio is null) and coalesce(s.uf_destino, 7) = 7
),
r as (
  select n.*, v.nome_parc vei_transp, v2.nome_parc vei_transp_redesp,
    exists (select 1 from ign where upper(n.app_transp) like '%' || ign.padrao || '%') app_ignorada,
    exists (select 1 from ign where upper(v.nome_parc) like '%' || ign.padrao || '%') vei_ignorada,
    n.fat + case extract(dow from n.fat)::int when 5 then 3 when 6 then 2 else 1 end as prazo
  from n left join vei v on v.placa = n.pe left join vei v2 on v2.placa = upper(regexp_replace(coalesce(n.placa_transb,''),'[^A-Za-z0-9]','','g'))
),
t as (
  select r.*,
    case when r.app_ignorada and r.vei_transp is not null and not r.vei_ignorada then 'placa'
         when r.app_transp is not null then 'romaneio' when r.vei_transp is not null then 'placa_cad' end fonte
  from r
)
select t.nunota::bigint, t.dt_neg, jsonb_build_array(
  t.codemp, t.nunota, t.numnota,
  to_char(t.dt_fatur at time zone 'America/Sao_Paulo','DD/MM/YYYY HH24:MI'),
  to_char(t.dt_entrega,'DD/MM/YYYY'),
  to_char(t.dt_reentrega,'DD/MM/YYYY'),
  case when t.motivo_reentrega is not null then t.motivo_reentrega || ' - ' || coalesce(t.motivo_reent_desc,'?') end,
  case when t.dt_reentrega is not null then 'Teve Reentrega' else 'OK' end,
  nullif(concat_ws('; ',
    case when t.dt_entrega > t.prazo then 'Atraso' end,
    case when t.dt_reentrega is not null then 'Reentrega' || coalesce(' (' || t.motivo_reent_desc || ')', '') end,
    case when t.tipo_devolucao is not null then 'Devolução' end), ''),
  to_char(t.dt_reg_reentrega,'DD/MM/YYYY'),
  t.placa_reentrega,
  t.tipo_devolucao,
  case when t.dt_entrega is not null and t.tipo_devolucao is null and t.dt_reentrega is null and t.dt_entrega <= t.prazo then 1 else 0 end,
  case t.fonte when 'placa' then t.vei_transp when 'romaneio' then t.app_transp when 'placa_cad' then t.vei_transp end,
  nullif(t.pe,''),
  coalesce(t.transp_redesp, t.vei_transp_redesp), t.placa_transb, t.romaneio, t.ponto_apoio, t.app_rota, t.nome_parc, t.codparc, t.motorista,
  case t.fonte when 'placa' then 'Dono da placa (romaneio: ' || t.app_transp || ')' when 'romaneio' then 'Romaneio (Sankhya)'
    when 'placa_cad' then 'Placa no cadastro de veículos' else 'Sem transportadora' end,
  case when t.app_pendentes is null then 'Sem romaneio no app' when t.motorista is null then 'Sem motorista no app' else 'App' end,
  to_char(t.dh_baixa_canhoto at time zone 'America/Sao_Paulo','DD/MM/YYYY HH24:MI'),
  null
) from t
$function$;

-- 22/12/2026 (2): o Deivid conferiu e o Sankhya está certo; o nome errado (agregados) vinha do app.
-- Transportadora de entrega = dona da placa no cadastro de veículos do Sankhya. O nome do romaneio do app
-- só entra quando a placa não existe no cadastro do Sankhya (e a nota aparece na Auditoria para cadastrar a placa).
-- drop table if exists otif.transp_ignorar;  -- NÃO aplicado (o Supabase pediu confirmação); a tabela ficou no banco e não é usada
create or replace function otif.painel_calc(desde date, ate date)
 returns table(nunota bigint, dt_neg date, linha jsonb)
 language sql stable security definer set search_path to ''
as $function$
with vei as (
  select distinct on (placa) placa, nome_parc from otif.sk_veiculo where placa is not null
  order by placa, (ativo = 'S') desc, atualizado_em desc
),
n as (
  select s.*, (s.dt_fatur at time zone 'America/Sao_Paulo')::date fat,
    upper(regexp_replace(coalesce(s.placa_entrega,''),'[^A-Za-z0-9]','','g')) pe,
    a.motorista, a.rota app_rota, nullif(a.transportadora,'** Nao definido **') app_transp, a.pendentes app_pendentes, mr.descricao motivo_reent_desc
  from otif.sk_nota s left join otif.app_romaneio a on a.romaneio = s.romaneio
  left join otif.motivo_reentrega mr on mr.codigo = s.motivo_reentrega
  where s.dt_neg between desde and ate and not (s.codtipoper = 971 and s.romaneio is null) and coalesce(s.uf_destino, 7) = 7
),
t as (
  select n.*, v.nome_parc vei_transp, v2.nome_parc vei_transp_redesp,
    n.fat + case extract(dow from n.fat)::int when 5 then 3 when 6 then 2 else 1 end as prazo
  from n left join vei v on v.placa = n.pe left join vei v2 on v2.placa = upper(regexp_replace(coalesce(n.placa_transb,''),'[^A-Za-z0-9]','','g'))
)
select t.nunota::bigint, t.dt_neg, jsonb_build_array(
  t.codemp, t.nunota, t.numnota,
  to_char(t.dt_fatur at time zone 'America/Sao_Paulo','DD/MM/YYYY HH24:MI'),
  to_char(t.dt_entrega,'DD/MM/YYYY'),
  to_char(t.dt_reentrega,'DD/MM/YYYY'),
  case when t.motivo_reentrega is not null then t.motivo_reentrega || ' - ' || coalesce(t.motivo_reent_desc,'?') end,
  case when t.dt_reentrega is not null then 'Teve Reentrega' else 'OK' end,
  nullif(concat_ws('; ',
    case when t.dt_entrega > t.prazo then 'Atraso' end,
    case when t.dt_reentrega is not null then 'Reentrega' || coalesce(' (' || t.motivo_reent_desc || ')', '') end,
    case when t.tipo_devolucao is not null then 'Devolução' end), ''),
  to_char(t.dt_reg_reentrega,'DD/MM/YYYY'),
  t.placa_reentrega,
  t.tipo_devolucao,
  case when t.dt_entrega is not null and t.tipo_devolucao is null and t.dt_reentrega is null and t.dt_entrega <= t.prazo then 1 else 0 end,
  coalesce(t.vei_transp, case when t.pe <> '' then t.app_transp end),
  nullif(t.pe,''),
  coalesce(t.transp_redesp, t.vei_transp_redesp), t.placa_transb, t.romaneio, t.ponto_apoio, t.app_rota, t.nome_parc, t.codparc, t.motorista,
  case when t.vei_transp is not null then 'Cadastro de veículos (Sankhya)'
    when t.pe <> '' and t.app_transp is not null then 'Placa fora do cadastro do Sankhya'
    else 'Sem transportadora' end,
  case when t.app_pendentes is null then 'Sem romaneio no app' when t.motorista is null then 'Sem motorista no app' else 'App' end,
  to_char(t.dh_baixa_canhoto at time zone 'America/Sao_Paulo','DD/MM/YYYY HH24:MI'),
  null
) from t
$function$;
create or replace function otif.painel_calc(desde date, ate date)
 returns table(nunota bigint, dt_neg date, linha jsonb)
 language sql stable security definer set search_path to ''
as $function$
with vei as (
  select distinct on (placa) placa, nome_parc from otif.sk_veiculo where placa is not null
  order by placa, (ativo = 'S') desc, atualizado_em desc
),
n as (
  select s.*, (s.dt_fatur at time zone 'America/Sao_Paulo')::date fat,
    upper(regexp_replace(coalesce(nullif(s.placa_entrega,''), s.placa, ''),'[^A-Za-z0-9]','','g')) pe,
    a.motorista, a.rota app_rota, nullif(a.transportadora,'** Nao definido **') app_transp, a.pendentes app_pendentes, mr.descricao motivo_reent_desc
  from otif.sk_nota s left join otif.app_romaneio a on a.romaneio = s.romaneio
  left join otif.motivo_reentrega mr on mr.codigo = s.motivo_reentrega
  where s.dt_neg between desde and ate and not (s.codtipoper = 971 and s.romaneio is null) and coalesce(s.uf_destino, 7) = 7
),
t as (
  select n.*, v.nome_parc vei_transp, v2.nome_parc vei_transp_redesp,
    n.fat + case extract(dow from n.fat)::int when 5 then 3 when 6 then 2 else 1 end as prazo
  from n left join vei v on v.placa = n.pe left join vei v2 on v2.placa = upper(regexp_replace(coalesce(n.placa_transb,''),'[^A-Za-z0-9]','','g'))
)
select t.nunota::bigint, t.dt_neg, jsonb_build_array(
  t.codemp, t.nunota, t.numnota,
  to_char(t.dt_fatur at time zone 'America/Sao_Paulo','DD/MM/YYYY HH24:MI'),
  to_char(t.dt_entrega,'DD/MM/YYYY'),
  to_char(t.dt_reentrega,'DD/MM/YYYY'),
  case when t.motivo_reentrega is not null then t.motivo_reentrega || ' - ' || coalesce(t.motivo_reent_desc,'?') end,
  case when t.dt_reentrega is not null then 'Teve Reentrega' else 'OK' end,
  nullif(concat_ws('; ',
    case when t.dt_entrega > t.prazo then 'Atraso' end,
    case when t.dt_reentrega is not null then 'Reentrega' || coalesce(' (' || t.motivo_reent_desc || ')', '') end,
    case when t.tipo_devolucao is not null then 'Devolução' end), ''),
  to_char(t.dt_reg_reentrega,'DD/MM/YYYY'),
  t.placa_reentrega,
  t.tipo_devolucao,
  case when t.dt_entrega is not null and t.tipo_devolucao is null and t.dt_reentrega is null and t.dt_entrega <= t.prazo then 1 else 0 end,
  coalesce(t.vei_transp, case when t.pe <> '' then t.app_transp end),
  nullif(t.pe,''),
  coalesce(t.transp_redesp, t.vei_transp_redesp), t.placa_transb, t.romaneio, t.ponto_apoio, t.app_rota, t.nome_parc, t.codparc, t.motorista,
  case when t.vei_transp is not null then 'Cadastro de veículos (Sankhya)'
    when t.pe <> '' and t.app_transp is not null then 'Placa fora do cadastro do Sankhya'
    else 'Sem transportadora' end,
  case when t.app_pendentes is null then 'Sem romaneio no app' when t.motorista is null then 'Sem motorista no app' else 'App' end,
  to_char(t.dh_baixa_canhoto at time zone 'America/Sao_Paulo','DD/MM/YYYY HH24:MI'),
  null
) from t
$function$;

-- 22/12: nota sem romaneio e sem placa fica fora do OTIF (volta sozinha quando lançarem)
create or replace function otif.painel_calc(desde date, ate date)
 returns table(nunota bigint, dt_neg date, linha jsonb)
 language sql stable security definer set search_path to ''
as $function$
with vei as (
  select distinct on (placa) placa, nome_parc from otif.sk_veiculo where placa is not null
  order by placa, (ativo = 'S') desc, atualizado_em desc
),
n as (
  select s.*, (s.dt_fatur at time zone 'America/Sao_Paulo')::date fat,
    upper(regexp_replace(coalesce(nullif(s.placa_entrega,''), s.placa, ''),'[^A-Za-z0-9]','','g')) pe,
    a.motorista, a.rota app_rota, nullif(a.transportadora,'** Nao definido **') app_transp, a.pendentes app_pendentes, mr.descricao motivo_reent_desc
  from otif.sk_nota s left join otif.app_romaneio a on a.romaneio = s.romaneio
  left join otif.motivo_reentrega mr on mr.codigo = s.motivo_reentrega
  where s.dt_neg between desde and ate and not (s.codtipoper = 971 and s.romaneio is null) and coalesce(s.uf_destino, 7) = 7
    and not (s.romaneio is null and coalesce(s.placa_entrega,'') = '' and coalesce(s.placa,'') = '')
),
t as (
  select n.*, v.nome_parc vei_transp, v2.nome_parc vei_transp_redesp,
    n.fat + case extract(dow from n.fat)::int when 5 then 3 when 6 then 2 else 1 end as prazo
  from n left join vei v on v.placa = n.pe left join vei v2 on v2.placa = upper(regexp_replace(coalesce(n.placa_transb,''),'[^A-Za-z0-9]','','g'))
)
select t.nunota::bigint, t.dt_neg, jsonb_build_array(
  t.codemp, t.nunota, t.numnota,
  to_char(t.dt_fatur at time zone 'America/Sao_Paulo','DD/MM/YYYY HH24:MI'),
  to_char(t.dt_entrega,'DD/MM/YYYY'),
  to_char(t.dt_reentrega,'DD/MM/YYYY'),
  case when t.motivo_reentrega is not null then t.motivo_reentrega || ' - ' || coalesce(t.motivo_reent_desc,'?') end,
  case when t.dt_reentrega is not null then 'Teve Reentrega' else 'OK' end,
  nullif(concat_ws('; ',
    case when t.dt_entrega > t.prazo then 'Atraso' end,
    case when t.dt_reentrega is not null then 'Reentrega' || coalesce(' (' || t.motivo_reent_desc || ')', '') end,
    case when t.tipo_devolucao is not null then 'Devolução' end), ''),
  to_char(t.dt_reg_reentrega,'DD/MM/YYYY'),
  t.placa_reentrega,
  t.tipo_devolucao,
  case when t.dt_entrega is not null and t.tipo_devolucao is null and t.dt_reentrega is null and t.dt_entrega <= t.prazo then 1 else 0 end,
  coalesce(t.vei_transp, case when t.pe <> '' then t.app_transp end),
  nullif(t.pe,''),
  coalesce(t.transp_redesp, t.vei_transp_redesp), t.placa_transb, t.romaneio, t.ponto_apoio, t.app_rota, t.nome_parc, t.codparc, t.motorista,
  case when t.vei_transp is not null then 'Cadastro de veículos (Sankhya)'
    when t.pe <> '' and t.app_transp is not null then 'Placa fora do cadastro do Sankhya'
    else 'Sem transportadora' end,
  case when t.app_pendentes is null then 'Sem romaneio no app' when t.motorista is null then 'Sem motorista no app' else 'App' end,
  to_char(t.dh_baixa_canhoto at time zone 'America/Sao_Paulo','DD/MM/YYYY HH24:MI'),
  null
) from t
$function$;

-- 22/12: painel mostra a hora da última importação do Sankhya ("u")
create or replace function otif.otif_painel_dados(desde date, ate date)
 returns json language sql stable security definer set search_path to ''
as $function$
select ('{"u":' || coalesce(to_json(to_char((select max(i.finalizado_em) from otif.importacao i where i.fonte = 'sankhya' and i.status = 'ok') at time zone 'America/Sao_Paulo', 'DD/MM/YYYY "às" HH24:MI'))::text, 'null')
  || ',"c":["EMPRESA","NUNOTA","NUMNOTA","FATURAMENTO","ENTREGA","REENTREGA","MOTIVO REENTREGA","ANALISE REENTREGA","RESUMO EVENTOS","REGISTRO REENTREGA","PLACA REENTREGA","TIPO DEVOLUCAO","RESULT OTIF","TRANSPORTADORA ENTREGA","PLACA ENTREGA","TRANSPORTADORA REDESPACHO","PLACA REDESPACHO","ROMANEIO","PONTO APOIO","ROTA WMS","NOMEPARC","CODPARC","MOTORISTA APP","FONTE TRANSPORTADORA","BAIXA APP","BAIXA CANHOTO","OCORRENCIA APP"],"r":['
  || coalesce((select string_agg(p.linha::text, ',') from otif.painel_linha p where p.dt_neg between desde and ate), '') || ']}')::json
$function$;
