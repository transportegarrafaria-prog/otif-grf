# OTIF GRF

- `painel/index.html` — painel OTIF (abre direto no navegador; recebe as planilhas do Sankhya). Versão atual: v17.
- `supabase/functions/importar-app` — função que baixa diariamente os CSVs de Entregas e Ocorrências do Portal de Entregas (somente leitura).
- `supabase/migrations` — tabelas do schema `otif`.

Segredos (cadastrados no Supabase, nunca no código): `PORTAL_USER`, `PORTAL_PASS`.
