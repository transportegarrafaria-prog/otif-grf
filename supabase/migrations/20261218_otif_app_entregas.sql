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
