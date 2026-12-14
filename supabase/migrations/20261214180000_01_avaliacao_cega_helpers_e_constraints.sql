-- Escalei — avaliação cega (1/5): helpers de revelação/participação + constraints
-- Preparado em 2026-12-14 para a branch fix/avaliacao-cega-2026-12-14.
-- NÃO APLICADO. Aplicar somente com aprovação explícita, na ordem do README.
--
-- Base: exportação somente leitura de 2026-12-14 (supabase/export-2026-12-14/).
-- Schema real conferido: public.avaliacoes(id, contratacao_id, avaliador_tipo,
-- avaliado_id, nota numeric(3,2), comentario, created_at, avaliado_tipo).
--
-- Regra de revelação (única, derivada — sem campo novo):
--   revelada <=> existe avaliação do OUTRO lado na mesma contratação
--                OU created_at <= now() - 72 horas.
-- É a mesma regra que avaliacoes_visiveis já tinha na exportação; aqui ela vira
-- função reutilizável para policy/RPC/trigger sem recursão de RLS.
--
-- Por que SECURITY DEFINER nos helpers: a policy de SELECT de `avaliacoes`
-- precisa consultar a própria tabela (outro lado) e `contratacoes`. Subquery
-- direta na policy sobre a mesma tabela pode gerar "infinite recursion detected
-- in policy". Os helpers rodam como owner (postgres; RLS não é FORCED na
-- exportação) e retornam apenas booleanos — não expõem nota/comentário.
-- search_path fixo em public, pg_temp por último é evitado de propósito:
-- apenas 'public' (auth.uid() é schema-qualificado pelo Supabase).

begin;

-- ---------------------------------------------------------------------------
-- avaliacao_revelada: a avaliação (contratação + created_at) já pode ser vista
-- pelo outro lado / entrar em média e ranking?
-- ---------------------------------------------------------------------------
create or replace function public.avaliacao_revelada(
  p_contratacao_id uuid,
  p_created_at     timestamptz
)
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $function$
  select
    p_contratacao_id is not null
    and (
      -- prazo de 72h da avaliação já vencido
      (p_created_at is not null and p_created_at <= now() - interval '72 hours')
      -- ou os dois lados avaliaram (tipos distintos na mesma contratação)
      or (
        select count(distinct a.avaliador_tipo) >= 2
        from public.avaliacoes a
        where a.contratacao_id = p_contratacao_id
      )
    );
$function$;

comment on function public.avaliacao_revelada(uuid, timestamptz) is
  'Avaliação cega: true se os dois lados avaliaram a contratação ou se created_at passou de 72h. Retorna só booleano.';

-- ---------------------------------------------------------------------------
-- usuario_e_avaliador: auth.uid() é o lado avaliador desta contratação?
-- (profissional da contratação ou empresa da contratação, conforme o tipo)
-- ---------------------------------------------------------------------------
create or replace function public.usuario_e_avaliador(
  p_contratacao_id uuid,
  p_avaliador_tipo text
)
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $function$
  select auth.uid() is not null and exists (
    select 1
    from public.contratacoes c
    left join public.profissionais p on p.id = c.profissional_id
    left join public.empresas     e on e.id = coalesce(c.empresa_id, (
      select v.empresa_id from public.vagas v where v.id = c.vaga_id
    ))
    where c.id = p_contratacao_id
      and (
        (p_avaliador_tipo = 'profissional' and p.usuario_id = auth.uid())
        or (p_avaliador_tipo = 'empresa'   and e.usuario_id = auth.uid())
      )
  );
$function$;

comment on function public.usuario_e_avaliador(uuid, text) is
  'true se auth.uid() é o profissional/empresa (conforme avaliador_tipo) da contratação.';

-- ---------------------------------------------------------------------------
-- usuario_e_avaliado: auth.uid() é dono do perfil avaliado?
-- Usado para "recebidas reveladas" na policy. Não basta ser participante:
-- quem recebe é o dono do perfil avaliado_id/avaliado_tipo.
-- ---------------------------------------------------------------------------
create or replace function public.usuario_e_avaliado(
  p_avaliado_id   uuid,
  p_avaliado_tipo text
)
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $function$
  select auth.uid() is not null and (
    (p_avaliado_tipo = 'profissional' and exists (
      select 1 from public.profissionais p
      where p.id = p_avaliado_id and p.usuario_id = auth.uid()))
    or
    (p_avaliado_tipo = 'empresa' and exists (
      select 1 from public.empresas e
      where e.id = p_avaliado_id and e.usuario_id = auth.uid()))
  );
$function$;

comment on function public.usuario_e_avaliado(uuid, text) is
  'true se auth.uid() é dono do perfil avaliado (profissional ou empresa).';

-- Helpers: sem acesso público/anônimo. authenticated precisa de EXECUTE porque
-- a policy de SELECT os avalia com os privilégios de quem consulta.
revoke all on function public.avaliacao_revelada(uuid, timestamptz) from public, anon;
revoke all on function public.usuario_e_avaliador(uuid, text)       from public, anon;
revoke all on function public.usuario_e_avaliado(uuid, text)        from public, anon;
grant execute on function public.avaliacao_revelada(uuid, timestamptz) to authenticated, service_role;
grant execute on function public.usuario_e_avaliador(uuid, text)       to authenticated, service_role;
grant execute on function public.usuario_e_avaliado(uuid, text)        to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Unicidade: uma avaliação por contratação e lado.
-- Na exportação já existe unique_avaliacao_por_contratacao
-- UNIQUE (contratacao_id, avaliador_tipo). Guard idempotente: só cria índice
-- único se nenhum índice único equivalente existir. Se houver duplicidades
-- legadas e o índice não existir, a criação falha de propósito (ver README:
-- consulta de pré-checagem) em vez de apagar avaliações.
-- ---------------------------------------------------------------------------
do $do$
begin
  if not exists (
    select 1
    from pg_index i
    join pg_class t on t.oid = i.indrelid
    join pg_namespace n on n.oid = t.relnamespace
    where n.nspname = 'public'
      and t.relname = 'avaliacoes'
      and i.indisunique
      and i.indpred is null
      and (
        select array_agg(a.attname::text order by k.ord)
        from unnest(i.indkey) with ordinality as k(attnum, ord)
        join pg_attribute a on a.attrelid = t.oid and a.attnum = k.attnum
      ) = array['contratacao_id', 'avaliador_tipo']
  ) then
    create unique index unique_avaliacao_por_contratacao
      on public.avaliacoes (contratacao_id, avaliador_tipo);
  end if;
end
$do$;

-- ---------------------------------------------------------------------------
-- Integridade de novas linhas (NOT VALID: não varre nem apaga legado; vale
-- para todo INSERT/UPDATE novo, inclusive service_role).
--  - contratação obrigatória (órfã com contratacao_id null, possível no insert
--    direto antigo, não entra em view/média/ranking e não deve nascer mais);
--  - par avaliador/avaliado coerente (profissional->empresa ou
--    empresa->profissional), com avaliado_tipo não nulo.
-- Validar depois da limpeza do legado: ver README (VALIDATE CONSTRAINT).
-- ---------------------------------------------------------------------------
do $do$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'avaliacoes_contratacao_obrigatoria_check'
      and conrelid = 'public.avaliacoes'::regclass
  ) then
    alter table public.avaliacoes
      add constraint avaliacoes_contratacao_obrigatoria_check
      check (contratacao_id is not null) not valid;
  end if;

  if not exists (
    select 1 from pg_constraint
    where conname = 'avaliacoes_par_tipos_check'
      and conrelid = 'public.avaliacoes'::regclass
  ) then
    alter table public.avaliacoes
      add constraint avaliacoes_par_tipos_check
      check (
        avaliado_tipo is not null
        and (
          (avaliador_tipo = 'profissional' and avaliado_tipo = 'empresa')
          or (avaliador_tipo = 'empresa' and avaliado_tipo = 'profissional')
        )
      ) not valid;
  end if;
end
$do$;

commit;
