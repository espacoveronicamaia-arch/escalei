-- Escalei — avaliação cega (3/5): RLS e grants de avaliacoes/views
-- Preparado em 2026-12-14. NÃO APLICADO. Ver README para ordem/aplicação.
--
-- Estado exportado que isto corrige:
--   * aval_insert_participante: qualquer participante inseria DIRETO em
--     avaliacoes, podendo forjar avaliador_tipo (avaliar "como" o outro
--     lado), avaliado_id/avaliado_tipo arbitrários, contratacao_id null e
--     até created_at retroativo (revelação imediata por "72h"). Sem validar
--     status, fim do evento, prazo ou nota baixa com comentário.
--   * aval_select_cega + avaliacoes_select_revelado: leitura TO public
--     (inclui anon) de toda avaliação revelada direto na tabela; e nenhuma
--     leitura da própria avaliação enviada antes da revelação.
--   * grants: anon e authenticated tinham TODOS os privilégios (SELECT,
--     INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER) na tabela e
--     nas 3 views; RLS era a única barreira — e não havia policy de
--     UPDATE/DELETE, mas TRUNCATE não passa por RLS.
--
-- Novo desenho:
--   * Escrita só pelas RPCs SECURITY DEFINER avaliar_empresa /
--     avaliar_profissional (migration 04). Sem policy de INSERT/UPDATE/
--     DELETE e sem grant de escrita para anon/authenticated.
--   * Leitura da tabela só para authenticated: próprias enviadas (sempre,
--     para o app mostrar "enviada — aguardando a outra parte") + recebidas
--     já reveladas + admin pela regra existente public.is_admin() (sem
--     copiar/ampliar a regra; nenhum e-mail é reproduzido aqui).
--   * anon: nenhum acesso a avaliacoes nem às views de avaliação/ranking.
--     O app só usa essas views após login (perfil, histórico, ranking).
--   * Views: SELECT só para authenticated; escrita revogada. A trava cega
--     está na definição da view (migration 02, security_invoker=false
--     justificado lá).

begin;

-- RLS já estava habilitado (não forçado) na exportação; reafirmar é idempotente.
-- NÃO usar FORCE: as RPCs/trigger SECURITY DEFINER (owner postgres) precisam
-- escrever fora da RLS do chamador; forçar quebraria esse caminho.
alter table public.avaliacoes enable row level security;

-- Remove as policies antigas (nomes conferidos na exportação).
drop policy if exists aval_insert_participante    on public.avaliacoes;
drop policy if exists aval_select_cega            on public.avaliacoes;
drop policy if exists avaliacoes_select_revelado  on public.avaliacoes;
-- Idempotência em reaplicação desta migration:
drop policy if exists aval_select_propria_ou_revelada on public.avaliacoes;

create policy aval_select_propria_ou_revelada
  on public.avaliacoes
  as permissive
  for select
  to authenticated
  using (
    public.is_admin()
    or public.usuario_e_avaliador(contratacao_id, avaliador_tipo)
    or (
      public.avaliacao_revelada(contratacao_id, created_at)
      and public.usuario_e_avaliado(avaliado_id, avaliado_tipo)
    )
  );

-- Sem policies de INSERT/UPDATE/DELETE: negado para anon/authenticated.
-- service_role continua com acesso total (bypass de RLS do Supabase) para
-- operação/suporte — não é caminho do app.

-- ---------------------------------------------------------------------------
-- Grants mínimos
-- ---------------------------------------------------------------------------
revoke all on table public.avaliacoes from public, anon, authenticated;
grant select on table public.avaliacoes to authenticated;
grant select, insert, update, delete on table public.avaliacoes to service_role;

revoke all on table public.avaliacoes_visiveis         from public, anon, authenticated;
revoke all on table public.avaliacoes_empresa_visiveis from public, anon, authenticated;
revoke all on table public.empresas_ranking            from public, anon, authenticated;
grant select on table public.avaliacoes_visiveis         to authenticated;
grant select on table public.avaliacoes_empresa_visiveis to authenticated;
grant select on table public.empresas_ranking            to authenticated;
grant select on table public.avaliacoes_visiveis         to service_role;
grant select on table public.avaliacoes_empresa_visiveis to service_role;
grant select on table public.empresas_ranking            to service_role;

-- is_admin(): já existia com EXECUTE para PUBLIC/anon/authenticated.
-- A policy acima a avalia como authenticated; anon não precisa (nem deve)
-- sondar quem é admin. Regra interna inalterada, sem ampliação.
revoke all on function public.is_admin(uuid) from public, anon;
grant execute on function public.is_admin(uuid) to authenticated, service_role;

-- minhas_avaliacoes_feitas(text): definição substituída na migration 04
-- (mesma assinatura/retorno). Aqui só o grant: fora anon/public.
revoke all on function public.minhas_avaliacoes_feitas(text) from public, anon;
grant execute on function public.minhas_avaliacoes_feitas(text) to authenticated, service_role;

commit;
