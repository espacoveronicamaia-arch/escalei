-- Escalei — avaliação cega (4/5): RPCs dos dois lados + trigger de média
-- Preparado em 2026-12-14. NÃO APLICADO. Ver README para ordem/aplicação.
--
-- Assinaturas finais para o app (contrato com a frente de app):
--   public.avaliar_empresa(p_contratacao_id uuid, p_nota numeric,
--                          p_comentario text default null) returns jsonb
--   public.avaliar_profissional(p_contratacao_id uuid, p_nota numeric,
--                               p_comentario text default null) returns jsonb
--   Retorno: {"ok": true, "revelada": boolean}
--         ou {"ok": false, "erro": "mensagem em pt-BR"}
--   (avaliar_empresa já existia com essa assinatura/retorno; "revelada" é
--   campo novo e retrocompatível: false = aguardando a outra parte.)
--   public.minhas_avaliacoes_feitas(p_tipo text)
--     returns table(contratacao_id uuid)   -- inalterada
--
-- Na exportação NÃO existia RPC empresa->profissional (a inspeção antiga
-- citava avaliar_profissional/empresa_avaliar_profissional, ausentes das 34
-- funções exportadas): a empresa inseria direto na tabela. avaliar_profissional
-- é nova e espelha as validações de avaliar_empresa.
--
-- Correções em avaliar_empresa:
--   * REMOVIDO o UPDATE direto de empresas.nota_media com AVG de TODAS as
--     avaliações (vazava a nota antes da revelação e sobrescrevia o trigger,
--     ainda com round de 1 casa contra 2 do trigger). Média persistida agora
--     é só do trigger, só com reveladas.
--   * Prazo: avaliar só após hora_termino e até hora_termino + 72h (janela
--     que o app já exibe: "Prazo de avaliação: 72h após término do evento").
--     Sem teto, o outro lado poderia avaliar depois de ver a avaliação
--     revelada pelas 72h — a cegueira acabaria por desenho.
--   * Nota validada (0 a 5, espelhando avaliacoes_nota_check) com erro em
--     jsonb em vez de exceção da constraint; nota <= 2 continua exigindo
--     comentário de 30+ caracteres (regra já existente, mantida nos dois lados).
--   * Concorrência/idempotência: trava a linha da contratação (serializa os
--     dois lados) e INSERT ... ON CONFLICT (contratacao_id, avaliador_tipo)
--     DO NOTHING apoiado em unique_avaliacao_por_contratacao; duplicidade
--     retorna ok=false, nunca atualiza a avaliação já enviada.
--   * created_at é do servidor (default now()); o cliente não informa mais
--     data, lado avaliado nem tipos — tudo derivado da contratação.
--   * Status exigido: 'confirmado' (mesmo da função exportada; o encerramento
--     do evento é derivado de vagas.hora_termino, como já era).
--
-- SECURITY DEFINER + search_path='public' nas três funções: escrevem/leem
-- fora da RLS do chamador, mas toda autorização é refeita dentro da função a
-- partir de auth.uid(). EXECUTE só para authenticated/service_role.

begin;

-- ---------------------------------------------------------------------------
-- Profissional avalia empresa (substitui a função exportada, mesma assinatura)
-- ---------------------------------------------------------------------------
create or replace function public.avaliar_empresa(
  p_contratacao_id uuid,
  p_nota           numeric,
  p_comentario     text default null
)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_prof_usuario_id uuid;
  v_empresa_id      uuid;
  v_hora_termino    timestamptz;
  v_avaliacao_id    uuid;
  v_revelada        boolean;
begin
  if auth.uid() is null then
    return jsonb_build_object('ok', false, 'erro', 'Faça login para avaliar');
  end if;

  if p_nota is null or p_nota < 0 or p_nota > 5 then
    return jsonb_build_object('ok', false, 'erro', 'Nota inválida');
  end if;

  -- Trava a contratação: serializa avaliações simultâneas dos dois lados.
  select p.usuario_id,
         coalesce(c.empresa_id, v.empresa_id),
         v.hora_termino
    into v_prof_usuario_id, v_empresa_id, v_hora_termino
  from public.contratacoes c
  join public.profissionais p on p.id = c.profissional_id
  join public.vagas v         on v.id = c.vaga_id
  where c.id = p_contratacao_id
    and c.status = 'confirmado'
  for update of c;

  if not found or v_empresa_id is null then
    return jsonb_build_object('ok', false, 'erro', 'Contratação não encontrada');
  end if;

  if v_prof_usuario_id is distinct from auth.uid() then
    return jsonb_build_object('ok', false, 'erro', 'Sem permissão');
  end if;

  if v_hora_termino > now() then
    return jsonb_build_object('ok', false, 'erro', 'O evento ainda não encerrou');
  end if;

  if now() > v_hora_termino + interval '72 hours' then
    return jsonb_build_object('ok', false, 'erro',
      'Prazo de avaliação encerrado (72h após o término do evento)');
  end if;

  if p_nota <= 2 and (p_comentario is null or length(trim(p_comentario)) < 30) then
    return jsonb_build_object('ok', false, 'erro',
      'Notas baixas exigem um comentário de pelo menos 30 caracteres explicando o motivo');
  end if;

  insert into public.avaliacoes
    (contratacao_id, avaliador_tipo, avaliado_tipo, avaliado_id, nota, comentario)
  values
    (p_contratacao_id, 'profissional', 'empresa', v_empresa_id, p_nota,
     nullif(trim(p_comentario), ''))
  on conflict (contratacao_id, avaliador_tipo) do nothing
  returning id into v_avaliacao_id;

  if v_avaliacao_id is null then
    return jsonb_build_object('ok', false, 'erro', 'Você já avaliou esta empresa');
  end if;

  -- Média persistida: responsabilidade exclusiva do trigger
  -- trg_recalcular_nota_media, e só se já houver revelação.
  select exists (
    select 1 from public.avaliacoes a
    where a.contratacao_id = p_contratacao_id
      and a.avaliador_tipo = 'empresa'
  ) into v_revelada;

  return jsonb_build_object('ok', true, 'revelada', v_revelada);
end;
$function$;

comment on function public.avaliar_empresa(uuid, numeric, text) is
  'Profissional avalia a empresa da contratação (janela: fim do evento até +72h). Retorna {ok, revelada} ou {ok:false, erro}.';

-- ---------------------------------------------------------------------------
-- Empresa avalia profissional (NOVA — espelho de avaliar_empresa)
-- ---------------------------------------------------------------------------
create or replace function public.avaliar_profissional(
  p_contratacao_id uuid,
  p_nota           numeric,
  p_comentario     text default null
)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_emp_usuario_id  uuid;
  v_profissional_id uuid;
  v_hora_termino    timestamptz;
  v_avaliacao_id    uuid;
  v_revelada        boolean;
begin
  if auth.uid() is null then
    return jsonb_build_object('ok', false, 'erro', 'Faça login para avaliar');
  end if;

  if p_nota is null or p_nota < 0 or p_nota > 5 then
    return jsonb_build_object('ok', false, 'erro', 'Nota inválida');
  end if;

  select e.usuario_id,
         c.profissional_id,
         v.hora_termino
    into v_emp_usuario_id, v_profissional_id, v_hora_termino
  from public.contratacoes c
  join public.vagas v    on v.id = c.vaga_id
  join public.empresas e on e.id = coalesce(c.empresa_id, v.empresa_id)
  where c.id = p_contratacao_id
    and c.status = 'confirmado'
  for update of c;

  if not found or v_profissional_id is null then
    return jsonb_build_object('ok', false, 'erro', 'Contratação não encontrada');
  end if;

  if v_emp_usuario_id is distinct from auth.uid() then
    return jsonb_build_object('ok', false, 'erro', 'Sem permissão');
  end if;

  if v_hora_termino > now() then
    return jsonb_build_object('ok', false, 'erro', 'O evento ainda não encerrou');
  end if;

  if now() > v_hora_termino + interval '72 hours' then
    return jsonb_build_object('ok', false, 'erro',
      'Prazo de avaliação encerrado (72h após o término do evento)');
  end if;

  if p_nota <= 2 and (p_comentario is null or length(trim(p_comentario)) < 30) then
    return jsonb_build_object('ok', false, 'erro',
      'Notas baixas exigem um comentário de pelo menos 30 caracteres explicando o motivo');
  end if;

  insert into public.avaliacoes
    (contratacao_id, avaliador_tipo, avaliado_tipo, avaliado_id, nota, comentario)
  values
    (p_contratacao_id, 'empresa', 'profissional', v_profissional_id, p_nota,
     nullif(trim(p_comentario), ''))
  on conflict (contratacao_id, avaliador_tipo) do nothing
  returning id into v_avaliacao_id;

  if v_avaliacao_id is null then
    return jsonb_build_object('ok', false, 'erro', 'Você já avaliou este profissional');
  end if;

  select exists (
    select 1 from public.avaliacoes a
    where a.contratacao_id = p_contratacao_id
      and a.avaliador_tipo = 'profissional'
  ) into v_revelada;

  return jsonb_build_object('ok', true, 'revelada', v_revelada);
end;
$function$;

comment on function public.avaliar_profissional(uuid, numeric, text) is
  'Empresa avalia o profissional da contratação (janela: fim do evento até +72h). Retorna {ok, revelada} ou {ok:false, erro}.';

revoke all on function public.avaliar_empresa(uuid, numeric, text)      from public, anon;
revoke all on function public.avaliar_profissional(uuid, numeric, text) from public, anon;
grant execute on function public.avaliar_empresa(uuid, numeric, text)      to authenticated, service_role;
grant execute on function public.avaliar_profissional(uuid, numeric, text) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- minhas_avaliacoes_feitas: mesma assinatura/retorno da exportada.
-- Ajuste: lado empresa resolve a empresa por coalesce(contratacoes.empresa_id,
-- vagas.empresa_id), igual às RPCs (contratacoes.empresa_id é nullable e a
-- versão exportada perderia avaliações feitas em contratações legadas sem
-- empresa_id). Só retorna contratações do próprio auth.uid().
-- ---------------------------------------------------------------------------
create or replace function public.minhas_avaliacoes_feitas(p_tipo text)
returns table(contratacao_id uuid)
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  if p_tipo not in ('profissional', 'empresa') then
    raise exception 'Tipo inválido: %', p_tipo;
  end if;

  if auth.uid() is null then
    return;
  end if;

  if p_tipo = 'profissional' then
    return query
    select a.contratacao_id
    from public.avaliacoes a
    join public.contratacoes c on c.id = a.contratacao_id
    join public.profissionais p on p.id = c.profissional_id
    where a.avaliador_tipo = 'profissional'
      and p.usuario_id = auth.uid();
  else
    return query
    select a.contratacao_id
    from public.avaliacoes a
    join public.contratacoes c on c.id = a.contratacao_id
    join public.vagas v on v.id = c.vaga_id
    join public.empresas e on e.id = coalesce(c.empresa_id, v.empresa_id)
    where a.avaliador_tipo = 'empresa'
      and e.usuario_id = auth.uid();
  end if;
end;
$function$;

comment on function public.minhas_avaliacoes_feitas(text) is
  'Contratações que o usuário autenticado já avaliou, por tipo (profissional|empresa).';

-- ---------------------------------------------------------------------------
-- Trigger de média persistida.
-- A função exportada já era cega (retornava cedo com um lado só e usava
-- avaliacoes_visiveis); o vazamento de média vinha do UPDATE direto dentro
-- de avaliar_empresa e da view empresas_ranking. Esta versão mantém a
-- intenção e corrige fragilidades:
--   * calcula direto de avaliacoes com a regra de revelação (sem depender
--     da view) e filtra avaliado_tipo junto de avaliado_id (a versão
--     exportada agrupava só por avaliado_id);
--   * ao revelar (2º lado), recalcula OS DOIS avaliados da contratação;
--   * cobre UPDATE/DELETE (correção/remoção administrativa via service_role
--     também recalcula só com reveladas), não apenas INSERT;
--   * um lado só e dentro das 72h: a média recalculada exclui a avaliação
--     nova e só grava se estiver diferente (IS DISTINCT FROM) — com a média
--     correta, nada muda antes da revelação;
--   * round de 2 casas (numeric(3,2)), igual ao trigger exportado.
-- Revelação só pela passagem das 72h (sem novo INSERT) não dispara trigger:
-- views/ranking de empresas são dinâmicos e corretos na leitura; a média
-- persistida é reconciliada pela função da migration 05 (manual ou cron
-- opcional aprovado à parte — ver README).
-- ---------------------------------------------------------------------------
create or replace function public.recalcular_nota_media()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_contratacao_id uuid;
  v_new_avaliado_id uuid;
  v_new_avaliado_tipo text;
  v_old_avaliado_id uuid;
  v_old_avaliado_tipo text;
  r record;
  v_media numeric;
begin
  if tg_op in ('INSERT', 'UPDATE') then
    v_contratacao_id    := new.contratacao_id;
    v_new_avaliado_id   := new.avaliado_id;
    v_new_avaliado_tipo := new.avaliado_tipo;
  end if;
  if tg_op in ('UPDATE', 'DELETE') then
    v_contratacao_id    := coalesce(v_contratacao_id, old.contratacao_id);
    v_old_avaliado_id   := old.avaliado_id;
    v_old_avaliado_tipo := old.avaliado_tipo;
  end if;

  if v_contratacao_id is null then
    if tg_op = 'DELETE' then return old; else return new; end if;
  end if;

  -- Selo existente: permite escrever nos campos protegidos de profissionais
  -- (trigger protege_campos_profissional). Escopo: só esta transação.
  perform set_config('app.bypass_protecao', 'on', true);

  -- Avaliados a reconciliar: o(s) desta linha (insert/update/delete) mais os
  -- das avaliações reveladas da contratação (ao revelar, os dois lados).
  -- Recalcular sempre com AVG só de reveladas é seguro mesmo com um lado só:
  -- a avaliação nova não entra na conta, logo a média não vaza nem muda se
  -- já estava correta; e um DELETE administrativo não deixa média órfã.
  for r in
    select distinct t.avaliado_id, t.avaliado_tipo
    from (
      select v_new_avaliado_id as avaliado_id, v_new_avaliado_tipo as avaliado_tipo
      union all
      select v_old_avaliado_id, v_old_avaliado_tipo
      union all
      select a.avaliado_id, a.avaliado_tipo
      from public.avaliacoes a
      where a.contratacao_id = v_contratacao_id
        and public.avaliacao_revelada(a.contratacao_id, a.created_at)
    ) t
    where t.avaliado_id is not null
      and t.avaliado_tipo in ('profissional', 'empresa')
  loop
    select coalesce(round(avg(a2.nota)::numeric, 2), 0)
      into v_media
    from public.avaliacoes a2
    where a2.avaliado_id = r.avaliado_id
      and a2.avaliado_tipo = r.avaliado_tipo
      and a2.avaliador_tipo = case r.avaliado_tipo
                                when 'profissional' then 'empresa'
                                else 'profissional'
                              end
      and public.avaliacao_revelada(a2.contratacao_id, a2.created_at);

    if r.avaliado_tipo = 'profissional' then
      update public.profissionais p
      set nota_media = v_media
      where p.id = r.avaliado_id
        and p.nota_media is distinct from v_media;
    else
      update public.empresas e
      set nota_media = v_media
      where e.id = r.avaliado_id
        and e.nota_media is distinct from v_media;
    end if;
  end loop;

  perform set_config('app.bypass_protecao', 'off', true);
  if tg_op = 'DELETE' then return old; else return new; end if;
end;
$function$;

comment on function public.recalcular_nota_media() is
  'Trigger: recalcula nota_media persistida só com avaliações reveladas (dois lados ou 72h).';

-- Recria o trigger cobrindo INSERT/UPDATE/DELETE (exportado: só INSERT,
-- nome trg_recalcular_nota_media — mantido).
drop trigger if exists trg_recalcular_nota_media on public.avaliacoes;
create trigger trg_recalcular_nota_media
  after insert or update or delete on public.avaliacoes
  for each row execute function public.recalcular_nota_media();

-- Função de trigger não é RPC: ninguém chama direto (estado exportado já era
-- só postgres/service_role).
revoke all on function public.recalcular_nota_media() from public, anon, authenticated;
grant execute on function public.recalcular_nota_media() to service_role;

commit;
