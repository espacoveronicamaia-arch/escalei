# Escalei — migrations da avaliação cega (2026-12-14)

**Estado: preparadas localmente para a branch `fix/avaliacao-cega-2026-12-14`.
Nada foi aplicado no Supabase, nada foi publicado.** Aplicação futura exige
aprovação explícita de Carlos, separada da preparação.

Base de conferência: exportação somente leitura de 2026-12-14
(`supabase/export-2026-12-14/` na branch: 3 views, 34 funções, 46 policies,
13 tabelas/143 colunas, 57 constraints, 44 índices, 7 triggers). Se o banco
mudou depois da exportação, reexportar e revisar antes de aplicar.

## O que muda (resumo)

Regra única de revelação: avaliação só aparece para o outro lado / entra em
média e ranking quando **os dois lados avaliaram** a contratação **ou**
passaram **72h do `created_at`** dela. Nota geral + comentário, sem critérios
novos. Janela para avaliar: do fim do evento (`vagas.hora_termino`) até
**+72h**, contratação `status='confirmado'`.

| Arquivo | Conteúdo |
|---|---|
| `20261214180000_01_avaliacao_cega_helpers_e_constraints.sql` | Helpers booleanos `avaliacao_revelada`, `usuario_e_avaliador`, `usuario_e_avaliado` (SECURITY DEFINER, sem expor nota); guard da unicidade `(contratacao_id, avaliador_tipo)`; checks `NOT VALID` de contratação obrigatória e par avaliador/avaliado coerente |
| `20261214180100_02_avaliacao_cega_views_reveladas.sql` | `avaliacoes_empresa_visiveis` com a trava cega (era o vazamento); `avaliacoes_visiveis` equivalente explícita; `empresas_ranking` mesma fórmula, só reveladas. Colunas/contratos preservados |
| `20261214180200_03_avaliacao_cega_policies_e_grants.sql` | Remove insert direto e leitura pública; SELECT na tabela só `authenticated`: próprias enviadas + recebidas reveladas + admin (`is_admin()` existente, sem ampliar); `anon` sem acesso a tabela/views; grants mínimos |
| `20261214180300_04_avaliacao_cega_rpcs_e_trigger.sql` | `avaliar_empresa` corrigida (sem UPDATE de média com todas as avaliações); **`avaliar_profissional` nova** (não existia na exportação); prazo/duplicidade/concorrência; trigger recalcula média só com reveladas; `minhas_avaliacoes_feitas` mesma assinatura |
| `20261214180400_05_avaliacao_cega_recalculo_agregados.sql` | `recalcular_notas_medias_reveladas()` idempotente + backfill único das médias persistidas (não apaga avaliações) |

Testes de aceite separados (não automáticos, transação com rollback):
`supabase/tests/avaliacao_cega_aceite.sql`.

### Contrato com o app

```sql
public.avaliar_empresa(p_contratacao_id uuid, p_nota numeric,
                       p_comentario text default null) returns jsonb
public.avaliar_profissional(p_contratacao_id uuid, p_nota numeric,
                            p_comentario text default null) returns jsonb
-- sucesso: {"ok": true, "revelada": boolean}  -- false = aguardando a outra parte
-- erro:    {"ok": false, "erro": "mensagem pt-BR"}
public.minhas_avaliacoes_feitas(p_tipo text) returns table(contratacao_id uuid)
```

O app corrigido precisa: usar RPC nos **dois** lados (insert direto em
`avaliacoes` passa a ser recusado), não enviar `created_at`/tipos/`avaliado_id`,
e tratar `revelada=false` como “Avaliação enviada — aguardando a outra parte”.
Views/ranking exigem usuário autenticado (anon revogado). Aplicar SQL e app
na mesma janela: app antigo com insert direto quebra após a migration 03, e
app novo chamando `avaliar_profissional` quebra antes da migration 04.

## Pré-condições antes de aplicar (futuro)

1. Aprovação explícita de Carlos para aplicar no Supabase (e, separadamente,
   para publicar o app corrigido). Confirmar se Cloudflare Pages publica do
   GitHub antes de qualquer merge/publicação.
2. Backup/exportação nova das definições + snapshot dos dados afetados
   (consultas abaixo). A exportação de 14/12 **não** é backup restaurável
   (sem linhas, sem Auth, sem segredos).
3. Pré-checagens de legado (somente leitura) — duplicidades, órfãs e pares
   incoerentes. Não apagar nada sem decisão; as constraints novas são
   `NOT VALID` justamente para não travar em legado, e views/médias já
   ignoram órfãs/incoerentes:

```sql
-- duplicidade por contratação/lado (esperado: 0 linhas; unique já existe)
select contratacao_id, avaliador_tipo, count(*)
from public.avaliacoes
where contratacao_id is not null
group by 1, 2 having count(*) > 1;

-- legado que as views/médias passarão a ignorar (contar, não apagar)
select count(*) as orfas_ou_incoerentes
from public.avaliacoes
where contratacao_id is null
   or avaliado_tipo is null
   or not ((avaliador_tipo='profissional' and avaliado_tipo='empresa')
        or (avaliador_tipo='empresa' and avaliado_tipo='profissional'));

-- snapshot "antes" das médias persistidas (guardar fora do banco)
select 'profissional' as tipo, id, nota_media from public.profissionais
union all
select 'empresa', id, nota_media from public.empresas
order by 1, 2;
```

4. Janela curta de manutenção ou horário de baixo uso: as migrations são
   transacionais e rápidas, mas a troca app+SQL precisa ser coordenada
   (item “Contrato com o app”). Sem janela, avaliar em horário sem eventos
   encerrando.
5. Contas controladas de teste (profissional, empresa, admin) para o roteiro
   pós-aplicação; não testar com clientes reais.

## Como aplicar (futuro, com aprovação)

Ordem obrigatória 01 → 05, cada arquivo em sua transação (já vêm com
`begin/commit`). Opções equivalentes:

- Supabase CLI (se o projeto local estiver linkado ao projeto certo):
  copiar `supabase/migrations/*.sql` para o repositório e `supabase db push`;
- ou SQL Editor do painel, um arquivo por vez, na ordem, conferindo o
  resultado de cada um antes do próximo — em especial o retorno do backfill
  da 05 (`profissionais_atualizados`/`empresas_atualizados`).

Não aplicar parcialmente e deixar: 02 sem 03 mantém insert direto forjável;
03 sem 04 deixa a empresa sem caminho de avaliação; 04 sem 05 mantém médias
legadas erradas. Se algo falhar no meio, parar e usar o rollback abaixo —
não “consertar na mão” em produção.

## Pós-72h e média persistida (limitação assumida)

Views e `empresas_ranking` são dinâmicos: revelam sozinhos após 72h.
`profissionais.nota_media`/`empresas.nota_media` são persistidos e **não**
mudam sozinhos com a passagem do tempo (trigger só dispara em escrita).
Sem automação aprovada, reconciliar manualmente:

```sql
select public.recalcular_notas_medias_reveladas();
-- idempotente; retorno esperado fora de revelações novas: 0 / 0 atualizados
```

`pg_cron` consta na exportação (versão 1.6.4), mas **nenhum job é criado por
estas migrations**. Se Carlos aprovar automação depois, passo separado e
revisado, por exemplo de hora em hora (conferir sintaxe/versão no projeto
antes; `cron.schedule` com mesmo nome substitui o job nas versões atuais):

```sql
-- OPCIONAL — só com aprovação explícita separada. NÃO faz parte das migrations.
select cron.schedule(
  'escalei-recalcular-notas-reveladas',
  '7 * * * *',
  $$select public.recalcular_notas_medias_reveladas()$$
);
-- desfazer: select cron.unschedule('escalei-recalcular-notas-reveladas');
```

## Verificações pós-aplicação

1. Rodar `supabase/tests/avaliacao_cega_aceite.sql` em ambiente controlado
   (branch/projeto de teste). Em produção, no máximo o roteiro manual com
   contas controladas: um lado avalia → outro não vê nota/comentário, média
   e ranking não mudam → outro avalia → revela e médias atualizam →
   duplicar é recusado.
2. Conferir objetos: policies de `avaliacoes` (só
   `aval_select_propria_ou_revelada`), grants sem `anon`, views com
   `security_invoker=false` (intencional, ver migration 02), trigger
   `trg_recalcular_nota_media` em INSERT/UPDATE/DELETE.
3. Rodar `recalcular_notas_medias_reveladas()` de novo: esperado 0/0.
4. Comparar médias com o snapshot “antes”: só devem mudar onde havia
   avaliação não revelada/órfã na conta antiga.
5. App: os dois lados avaliam pela RPC, botão some/“aguardando”, ranking e
   perfil público carregam logado, nada quebra deslogado.

## Rollback manual

Não há migration de rollback automática (de propósito: voltar reabre o
vazamento). Se a aplicação quebrar login/vaga/contratação/avaliação:

1. **Primeiro o app**: voltar a publicação para a versão anterior compatível
   com o estado do banco que ficar (app novo exige `avaliar_profissional`).
2. Banco: restaurar definições a partir da exportação de 14/12
   (`supabase/export-2026-12-14/views.sql`, `functions.sql`, `policies.sql`)
   apenas dos objetos tocados, na ordem inversa: policies/grants antigos →
   views antigas → `avaliar_empresa` antiga (remover `avaliar_profissional`,
   helpers e `recalcular_notas_medias_reveladas` só se nada mais os usar) →
   trigger antigo (só INSERT). Grants antigos eram amplos (anon/authenticated
   com tudo): restaurá-los é decisão consciente de emergência, não padrão.
3. Médias: restaurar `nota_media` do snapshot “antes” se o backfill for o
   problema; avaliações em si não são apagadas por estas migrations, então
   não há perda de avaliações para desfazer. Constraints `NOT VALID` novas
   podem ficar (não afetam leitura) ou ser removidas com
   `alter table public.avaliacoes drop constraint ...`.
4. Registrar o que foi revertido e por quê; reaplicar só após corrigir a
   causa e repetir o teste em ambiente controlado.

## Riscos e decisões registradas

- **Prazo de 72h para avaliar** (fim do evento + 72h) passa a ser imposto no
  banco; a função antiga não tinha teto. Avaliações de eventos antigos
  (botões legados na interface) serão recusadas com mensagem clara.
- **Revelação por 72h conta do `created_at` da avaliação**, como já era em
  `avaliacoes_visiveis` — não do fim do evento. Quem avalia no fim da janela
  só é revelado por tempo 72h depois de avaliar, se o outro lado não avaliar.
- **`security_invoker=false` mantido nas views** com justificativa na
  migration 02 (RLS das tabelas-base quebraria perfil público/ranking);
  compensação: definição só-reveladas + SELECT só para `authenticated`.
- **Admin** continua pela regra existente `is_admin()`; nada foi ampliado e
  nenhum e-mail é copiado nestas migrations.
- **`rank_geral` de profissionais** não tem função escritora na exportação e
  não é tocado aqui; ranking de profissionais continua dependendo de
  `nota_media` (agora só reveladas) e da ordenação do app. Fonte única de
  ranking é fase posterior do plano, fora desta correção.
- Nota `0` continua aceita pelo banco (constraint existente `0..5`); a
  interface usa 1–5 estrelas. Nota ≤ 2 exige comentário de 30+ caracteres
  nos dois lados (regra que já existia em `avaliar_empresa`).
