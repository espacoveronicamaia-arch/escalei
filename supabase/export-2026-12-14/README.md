# Escaleiapp — exportação Supabase somente leitura

**Projeto:** Escaleiapp (organização Carlos da Costa), produção, região `sa-east-1`  
**Data da exportação:** 2026-12-14, aproximadamente 17:01–17:12 (America/Sao_Paulo)  
**Método:** consultas somente leitura no SQL Editor/catálogo do Supabase, baixadas em CSV e organizadas nestes arquivos. Nenhuma alteração foi feita no banco nesta exportação.

## Inventário capturado

- Views `public`: **3**
- Funções `public`: **34**
- Policies: **46** (44 em `public`, 2 em `storage`)
- Tabelas `public`: **13**, com **143 colunas** no total; RLS habilitado nas 13 e não forçado
- Constraints: **57**
- Índices: **44**
- Triggers: **7**
- Grants/realtime/storage: **66 linhas** (34 conjuntos de grants de rotinas, 25 de tabelas/views, 6 tabelas em realtime e 1 bucket)
- Extensões: **6**
- Opções de relações: **26**
- Sequences capturadas: **0 linhas retornadas**
- Tipos customizados capturados: **0 linhas retornadas**

Tabelas capturadas: `activity_log`, `avaliacoes`, `candidaturas`, `contratacoes`, `disputas_falta`, `empresas`, `eventos`, `faltas`, `links_convite`, `notificacoes`, `profissionais`, `usuarios`, `vagas`.

## Arquivos

- `views.sql` — `CREATE OR REPLACE VIEW` a partir das definições capturadas.
- `functions.sql` — definições literais retornadas por `pg_get_functiondef`.
- `policies.sql` e `policies.json` — policies reconstruídas e valores capturados.
- `tables.json` — colunas, tipos, defaults, nulidade e estado de RLS.
- `constraints-indexes-triggers.sql` e `.json` — definições capturadas; constraints formatadas como `ALTER TABLE ... ADD CONSTRAINT`.
- `grants-realtime-storage.json` — grants, publicação realtime e bucket capturados.
- `extensions-relation-options.json` — extensões e opções/owners das relações capturadas.
- `manifest.json` — contagens, fontes CSV e SHA-256 dos arquivos gerados.

## Limitações

- Isto **não é um dump de dados** e não inclui linhas das tabelas, usuários do Auth, senhas, chaves ou segredos.
- É uma captura de definições do catálogo nos escopos consultados; não substitui um backup restaurável completo do projeto.
- Não inclui objetos fora dos escopos retornados pelas consultas, configurações do painel, Edge Functions, cron jobs, dados de storage ou configurações de Auth.
- Os arquivos SQL são registro do estado capturado, **não migrations aprovadas**. Não executar em produção sem revisão, ordem de dependências e aprovação explícita.
- A lista de tabelas/funções capturada é a retornada na exportação e pode divergir de inspeções anteriores; vale esta captura datada para o estado exportado.

## Revisão de segredos e dados pessoais

Varredura realizada nos arquivos gerados para JWTs, chaves, senhas e tokens literais: nenhum segredo literal encontrado. O termo `service_role` aparece apenas como nome de role em grants. Um e-mail administrativo já presente no `index.html` público do repositório aparece literalmente em quatro funções como parte da regra atual de administração; ele foi preservado para fidelidade da definição, sem reprodução neste README.

## SHA-256 dos arquivos de dados

- `views.sql` — SHA-256 `4446ce11ffb8df9639b38b2d760133df28b61a0b49c5b261cc97dd8314d14ff6`
- `functions.sql` — SHA-256 `13ab154b44cb58b923b053c413f65e6fc9a3fa27ef5727bdaf85ed389b1d535a`
- `policies.sql` — SHA-256 `4a46082bc6bd0484ff3494b77bdc053f56f5e73522227b3ab1cbeadfb6ee61b8`
- `policies.json` — SHA-256 `b1c4fcc84e514d11b16ab726d165b569d219b6829c65d0c2d3e9b1cc14f67c7d`
- `tables.json` — SHA-256 `b853b2b2941951cc97e4f66196a8c091e351314a94067cbb473648a06c162fb8`
- `constraints-indexes-triggers.sql` — SHA-256 `2823a69256191d678d5153023485cefc976b610cf4fb6c43dec965993f647288`
- `constraints-indexes-triggers.json` — SHA-256 `a5e44c96d26b0432c709611b7970213a077c27156b08e1040c6a1e46efbd2826`
- `grants-realtime-storage.json` — SHA-256 `d029d42645c06da4d8381c4cee8dd83e7c1fc197da6758a9906ae09dcb0715ec`
- `extensions-relation-options.json` — SHA-256 `597ad4c1d7eb2ff3270a5dca335f61095c67dc14a983365e2e9f16c6d1ebd18d`
