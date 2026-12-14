# Supabase — estado e versionamento

**Data do registro inicial:** 2026-12-14  
**Projeto:** Escaleiapp  
**Branch:** `fix/avaliacao-cega-2026-12-14`

## Situação atual

A exportação somente leitura das definições capturadas foi concluída em 2026-12-14 e está versionada nesta branch em [`export-2026-12-14/`](export-2026-12-14/), com inventário, limitações e hashes no README e no `manifest.json` da exportação.

Resumo da captura:

- 3 views e 34 funções em `public`;
- 46 policies (44 em `public`, 2 em `storage`);
- 13 tabelas em `public`, com 143 colunas e RLS habilitado;
- 57 constraints, 44 índices e 7 triggers;
- grants, realtime, bucket, extensões e opções de relações capturados;
- nenhuma sequence ou tipo customizado retornado nas consultas de exportação.

Isto é uma captura de definições do catálogo, não um dump de dados nem um backup restaurável completo. Não inclui linhas das tabelas, usuários do Auth, senhas, chaves ou segredos. Os arquivos SQL são registro do estado capturado, não migrations aprovadas.

Nenhuma alteração no Supabase foi feita na preparação nem na exportação. Qualquer correção no banco continua exigindo revisão e aprovação explícita de Carlos antes de ser preparada como migration e aplicada.

## Histórico da preparação

Na etapa inicial da Fase 0, as definições ainda não estavam exportadas nem versionadas. Este arquivo registrava essa pendência e a inspeção somente leitura de 2026-12-14, que havia identificado:

- Views: `avaliacoes_visiveis`, `avaliacoes_empresa_visiveis`, `empresas_ranking`.
- RLS ativado nas tabelas principais inspecionadas.
- Realtime em candidaturas, contratações, disputas de falta, notificações, profissionais e vagas; avaliações e empresas fora do realtime.
- Vazamentos a corrigir depois do backup/exportação:
  1. `avaliacoes_empresa_visiveis` sem condição de revelação (dois lados ou 72 horas).
  2. Policy de leitura pública de todas as linhas de `avaliacoes` observada na inspeção anterior.
  3. Médias e `empresas_ranking` incorporando avaliações ainda não reveladas.

A exportação datada é a referência do estado capturado para conferir novamente esses pontos antes de qualquer migration, inclusive porque a lista de tabelas/funções retornada pode divergir de inspeções anteriores.

## Próximo passo

Com a exportação versionada, o próximo passo é revisar as definições capturadas e, somente com aprovação explícita de Carlos, preparar as migrations de correção na branch. Merge, publicação e aplicação no Supabase não estão autorizados por este registro.
