-- Escalei — avaliação cega (5/5): recálculo seguro dos agregados persistidos
-- Preparado em 2026-12-14. NÃO APLICADO. Ver README para ordem/aplicação.
--
-- Problema: profissionais.nota_media e empresas.nota_media são persistidos.
--  1) Legado: podem incluir avaliação não revelada (UPDATE direto antigo de
--     avaliar_empresa; view de empresa sem trava). Precisam ser refeitos só
--     com reveladas, sem apagar nenhuma avaliação.
--  2) Passagem do tempo: revelação por 72h sem novo INSERT não dispara
--     trigger. Views e empresas_ranking são dinâmicos (corretos na leitura),
--     mas a nota_media persistida fica defasada até alguém recalcular.
--
-- Solução: função idempotente de recálculo geral, executável manualmente
-- (SQL Editor/postgres ou service_role) e agendável. O agendamento via
-- pg_cron é OPCIONAL e fica no README como passo separado com aprovação
-- própria — esta migration NÃO cria job nem promete automação: sem cron
-- aprovado, o recálculo pós-72h é manual (rodar a função, ex. 1x/dia).
-- A extensão pg_cron consta na exportação (1.6.4), mas existência da
-- extensão não é autorização para agendar.
--
-- A função só grava linhas cuja média muda (IS DISTINCT FROM), para não
-- gerar ruído/realtime à toa em profissionais. Retorna contagens para
-- conferência. EXECUTE negado a anon/authenticated: não é RPC do app.

begin;

create or replace function public.recalcular_notas_medias_reveladas()
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_prof_atualizados int := 0;
  v_emp_atualizadas  int := 0;
begin
  -- Selo existente para campos protegidos de profissionais (só esta transação).
  perform set_config('app.bypass_protecao', 'on', true);

  with medias as (
    select a.avaliado_id,
           round(avg(a.nota)::numeric, 2) as media
    from public.avaliacoes a
    where a.avaliado_tipo = 'profissional'
      and a.avaliador_tipo = 'empresa'
      and public.avaliacao_revelada(a.contratacao_id, a.created_at)
    group by a.avaliado_id
  )
  update public.profissionais p
  set nota_media = coalesce(m.media, 0)
  from (
    select p2.id, m2.media
    from public.profissionais p2
    left join medias m2 on m2.avaliado_id = p2.id
  ) m
  where p.id = m.id
    and p.nota_media is distinct from coalesce(m.media, 0);
  get diagnostics v_prof_atualizados = row_count;

  with medias as (
    select a.avaliado_id,
           round(avg(a.nota)::numeric, 2) as media
    from public.avaliacoes a
    where a.avaliado_tipo = 'empresa'
      and a.avaliador_tipo = 'profissional'
      and public.avaliacao_revelada(a.contratacao_id, a.created_at)
    group by a.avaliado_id
  )
  update public.empresas e
  set nota_media = coalesce(m.media, 0)
  from (
    select e2.id, m2.media
    from public.empresas e2
    left join medias m2 on m2.avaliado_id = e2.id
  ) m
  where e.id = m.id
    and e.nota_media is distinct from coalesce(m.media, 0);
  get diagnostics v_emp_atualizadas = row_count;

  perform set_config('app.bypass_protecao', 'off', true);

  return jsonb_build_object(
    'ok', true,
    'profissionais_atualizados', v_prof_atualizados,
    'empresas_atualizadas', v_emp_atualizadas,
    'recalculado_em', now()
  );
end;
$function$;

comment on function public.recalcular_notas_medias_reveladas() is
  'Recalcula nota_media de profissionais/empresas só com avaliações reveladas. Manual ou via cron opcional aprovado à parte; não é RPC do app.';

revoke all on function public.recalcular_notas_medias_reveladas() from public, anon, authenticated;
grant execute on function public.recalcular_notas_medias_reveladas() to service_role;

-- Backfill único na aplicação: corrige médias legadas que incluíam avaliação
-- não revelada. Não apaga nem altera avaliações; só nota_media persistida.
-- Antes de aplicar, capturar o "antes" com a consulta do README para poder
-- comparar/rollback. Resultado esperado: contagens >= 0; rodar de novo
-- depois deve retornar 0/0 (idempotente, salvo revelações novas por 72h).
select public.recalcular_notas_medias_reveladas() as backfill_avaliacao_cega;

commit;
