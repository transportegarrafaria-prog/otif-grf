-- Schema otif: dados do Portal de Entregas (app de monitoramento)
create schema if not exists otif;
revoke all on schema otif from anon, authenticated;

create table otif.config (
  id int primary key default 1 check (id = 1),
  import_token text not null default encode(gen_random_bytes(24), 'hex'),
  app_dias_retroativos int not null default 7,
  portal_url text  -- endereço do Portal de Entregas (preenchido direto no banco)
);
insert into otif.config default values;

create table otif.importacao (
  id bigint generated always as identity primary key,
  fonte text not null, origem text not null default 'manual',
  desde date, ate date, status text not null default 'executando',
  romaneios int, ocorrencias int, erro text,
  iniciado_em timestamptz not null default now(), finalizado_em timestamptz
);

create table otif.app_romaneio (
  romaneio bigint primary key, data date not null, motorista text, placa text, ponto_apoio text,
  transportadora text, rota text, entregas int, pendentes int, pct_concluido numeric,
  volumes_conferidos int, volumes_total int,
  importacao_id bigint references otif.importacao(id), atualizado_em timestamptz not null default now()
);
create index on otif.app_romaneio (data);

create table otif.app_ocorrencia (
  id bigint generated always as identity primary key, data date not null, romaneio bigint, placa text,
  motorista text, ponto_apoio text, transportadora text, rota text, nfe bigint, tipo text, item text,
  unidade text, qtd numeric, ocorrencia text, importacao_id bigint references otif.importacao(id)
);
create index on otif.app_ocorrencia (data);
create index on otif.app_ocorrencia (romaneio);

alter table otif.config enable row level security;
alter table otif.importacao enable row level security;
alter table otif.app_romaneio enable row level security;
alter table otif.app_ocorrencia enable row level security;

create or replace function otif.token_valido(t text) returns boolean
language sql security definer set search_path = '' as $$
  select exists(select 1 from otif.config where id = 1 and import_token = t and length(t) > 0)
$$;
revoke all on function otif.token_valido(text) from public, anon, authenticated;

-- Extensões e agendamento diário (06:50 BRT)
create extension if not exists pg_net;
create extension if not exists pg_cron;
-- select cron.schedule('otif-importar-app-diario', '50 9 * * *', $$select net.http_post(
--   url := 'https://<PROJETO>.supabase.co/functions/v1/importar-app',
--   headers := jsonb_build_object('Content-Type','application/json','x-import-token',(select import_token from otif.config)),
--   body := '{"origem":"agendada"}'::jsonb, timeout_milliseconds := 150000)$$);

-- Sankhya: notas de venda e veículos (importar-sankhya)
alter table otif.config
  add column sk_empresas int[] not null default '{2,5}',
  add column sk_tipos_venda int[] not null default '{900,902,904,971,914}',
  add column sk_dias_retroativos int not null default 10,
  add column sankhya_url text;  -- preenchido direto no banco
alter table otif.importacao add column notas int, add column veiculos int;

create table otif.sk_nota (
  nunota bigint primary key, numnota bigint, codemp int, codtipoper int, desc_tipoper text, statusnota text,
  dt_neg date, dt_fatur timestamptz, vlr_nota numeric, codparc int, nome_parc text, perfil text,
  romaneio bigint, romaneio_transb bigint, ponto_apoio text, id_rota int,
  placa text, placa_entrega text, placa_transb text, transp_redesp text, codparc_transp_redesp int,
  dt_entrega date, dt_entrega_wms date, pedido_entregue text, canhoto_recebido text,
  dh_baixa_canhoto timestamptz, codusu_canhoto int, tipo_devolucao int, motivo_devolucao int, fat_parcial text,
  importacao_id bigint references otif.importacao(id), atualizado_em timestamptz not null default now()
);
create index on otif.sk_nota (dt_neg);
create index on otif.sk_nota (romaneio);
create index on otif.sk_nota (numnota);
create table otif.sk_veiculo (
  codveiculo int primary key, placa text, codparc int, nome_parc text, ativo text, atualizado_em timestamptz not null default now()
);
create index on otif.sk_veiculo (placa);
alter table otif.sk_nota enable row level security;
alter table otif.sk_veiculo enable row level security;
