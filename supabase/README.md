# Supabase — estado e pendência de versionamento

**Data do registro:** 2026-12-14
**Projeto:** Escaleiapp

## Situação

As definições atuais do Supabase **ainda não estão versionadas neste repositório** e **ainda não foram exportadas** como backup verificável. Este arquivo é apenas o registro dessa pendência; ele não contém o SQL atual completo, porque esse SQL ainda não foi exportado de uma fonte verificável.

Nenhuma alteração no Supabase foi feita na etapa de preparação (Fase 0). Antes de qualquer correção no banco, é obrigatório exportar e versionar o estado atual.

## O que a inspeção somente leitura de 2026-12-14 confirmou que existe

- Tabelas: `assinaturas`, `avaliacoes`, `candidaturas`, `checkins`, `contratacoes`, `disputas_falta`, `empresas`, `eventos`, `notificacoes`, `profissionais`, `usuarios`, `vagas`, `vagas_candidatos`.
- Views: `avaliacoes_visiveis`, `avaliacoes_empresa_visiveis`, `empresas_ranking`.
- Funções relevantes: `avaliar_empresa`, `avaliar_profissional`, `empresa_avaliar_profissional`, `minhas_avaliacoes_feitas`, `recalcular_nota_media`, `recalcular_stats_profissional`, `recalcular_stats_empresa`, `atualizar_presenca_profissional`, `atualizar_rank_profissional`, `fazer_checkin`, `fazer_checkout`, `candidatar_vaga`, `contratar_candidato`, entre outras.
- Constraint única de uma avaliação por contratação e lado.
- RLS ativado nas tabelas principais inspecionadas.
- Realtime em candidaturas, contratações, disputas de falta, notificações, profissionais e vagas; avaliações e empresas fora do realtime.

## Vazamentos a corrigir (depois do backup/exportação)

1. `avaliacoes_empresa_visiveis` sem condição de revelação (dois lados ou 72 horas).
2. Policy de leitura pública de todas as linhas de `avaliacoes`.
3. Médias e `empresas_ranking` incorporando avaliações ainda não reveladas.

## Exportação pendente (antes de alterar qualquer coisa)

Exportar e versionar, a partir do painel/SQL do Supabase, sem registrar segredos:

- Definições completas das tabelas, constraints e índices.
- Definições das views `avaliacoes_visiveis`, `avaliacoes_empresa_visiveis` e `empresas_ranking`.
- Definições de todas as funções e triggers (incluindo recálculo de nota/estatísticas/ranking).
- Policies de RLS e grants de tabelas, views e funções.
- Configuração de realtime por tabela.
- Buckets e policies de storage usados pelo app.
- Registro da data/hora da exportação e do projeto de origem.

Só depois dessa exportação versionada — e com aprovação explícita de Carlos — qualquer migration de correção deve ser preparada, revisada e aplicada.
