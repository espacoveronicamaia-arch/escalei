-- Escalei — testes de aceite da avaliação cega (NÃO automáticos)
-- Preparado em 2026-12-14. NÃO executado contra produção.
--
-- COMO RODAR (somente ambiente controlado: branch do Supabase, projeto de
-- teste ou Supabase local, DEPOIS de aplicar as migrations 01–05):
--   psql "$DATABASE_URL_DO_AMBIENTE_DE_TESTE" -v ON_ERROR_STOP=1 \
--     -f supabase/tests/avaliacao_cega_aceite.sql
-- ou colar no SQL Editor do ambiente de teste.
--
-- Segurança do roteiro:
--   * Tudo dentro de UMA transação com ROLLBACK no fim: fixtures não ficam.
--   * IDs fixos e dados fictícios (@example.invalid); nenhum dado real,
--     nenhum segredo. Não rodar em produção sem revisão — mesmo com
--     rollback, o roteiro usa SET LOCAL ROLE e escreve fixtures temporárias.
--   * Pré-requisitos do ambiente: schema public igual ao exportado +
--     migrations 01–05, roles anon/authenticated/service_role e auth.uid()
--     do Supabase (lê request.jwt.claim.sub). Em Postgres puro sem o schema
--     auth do Supabase, o roteiro não roda como está.
--   * Cada cenário imprime NOTICE "PASSOU: ..." ou levanta exceção
--     "FALHOU: ...". Com ON_ERROR_STOP, a primeira falha para o roteiro e a
--     transação fica aberta para rollback manual (no psql: ROLLBACK;).
--
-- Cenários:
--   1. Um lado só (profissional): empresa não vê nota/comentário na tabela
--      nem nas views; nota_media da empresa e empresas_ranking não mudam;
--      profissional vê a própria enviada.
--   2. Duplicidade recusada (RPC) e insert direto recusado (RLS/grants).
--   3. Anon recusado em avaliacoes e nas views.
--   4. Dois lados: revelação imediata nas views/tabela; médias e ranking
--      atualizam só então.
--   5. 72h: um lado só + passagem do tempo simulada (created_at retroativo
--      feito como postgres, só no teste) revela; recálculo geral reconcilia
--      a média persistida defasada.
--   6. Prazo: evento encerrado há mais de 72h não aceita avaliação nova.

begin;

-- ---------------------------------------------------------------------------
-- Fixtures (como postgres/service_role do ambiente de teste)
-- ---------------------------------------------------------------------------
insert into public.usuarios (id, email, nome, tipo) values
  ('11111111-1111-4111-8111-111111111111', 'prof.teste@example.invalid', 'Profissional Teste', 'profissional'),
  ('22222222-2222-4222-8222-222222222222', 'emp.teste@example.invalid',  'Empresa Teste',      'empresa');

insert into public.profissionais (id, usuario_id, nome, nota_media, aprovado) values
  ('33333333-3333-4333-8333-333333333333',
   '11111111-1111-4111-8111-111111111111', 'Profissional Teste', 0, true);

insert into public.empresas (id, usuario_id, nome, nota_media) values
  ('44444444-4444-4444-8444-444444444444',
   '22222222-2222-4222-8222-222222222222', 'Empresa Teste', 0);

-- Vaga 1: encerrada há 1h (dentro da janela de avaliação)
-- Vaga 2: encerrada há 1h (cenário 72h, tempo simulado depois)
-- Vaga 3: encerrada há 80h (prazo vencido)
insert into public.vagas (id, empresa_id, titulo, funcao, data_evento, hora_termino, valor, status) values
  ('55555555-5555-4555-8555-555555555551', '44444444-4444-4444-8444-444444444444',
   'TESTE CEGO 1', 'Garçom', now() - interval '3 hours',  now() - interval '1 hour',  100, 'encerrada'),
  ('55555555-5555-4555-8555-555555555552', '44444444-4444-4444-8444-444444444444',
   'TESTE CEGO 2', 'Garçom', now() - interval '3 hours',  now() - interval '1 hour',  100, 'encerrada'),
  ('55555555-5555-4555-8555-555555555553', '44444444-4444-4444-8444-444444444444',
   'TESTE CEGO 3', 'Garçom', now() - interval '83 hours', now() - interval '80 hours', 100, 'encerrada');

insert into public.contratacoes (id, vaga_id, profissional_id, empresa_id, status) values
  ('66666666-6666-4666-8666-666666666661', '55555555-5555-4555-8555-555555555551',
   '33333333-3333-4333-8333-333333333333', '44444444-4444-4444-8444-444444444444', 'confirmado'),
  ('66666666-6666-4666-8666-666666666662', '55555555-5555-4555-8555-555555555552',
   '33333333-3333-4333-8333-333333333333', '44444444-4444-4444-8444-444444444444', 'confirmado'),
  ('66666666-6666-4666-8666-666666666663', '55555555-5555-4555-8555-555555555553',
   '33333333-3333-4333-8333-333333333333', '44444444-4444-4444-8444-444444444444', 'confirmado');

-- ---------------------------------------------------------------------------
-- Cenário 1: só o profissional avalia a contratação 1 (nota 4)
-- ---------------------------------------------------------------------------
set local role authenticated;
select set_config('request.jwt.claim.sub',
                  '11111111-1111-4111-8111-111111111111', true);

do $$
declare v jsonb;
begin
  v := public.avaliar_empresa(
    '66666666-6666-4666-8666-666666666661', 4, 'TESTE CEGO — PROFISSIONAL');
  if not (v->>'ok')::boolean or (v->>'revelada')::boolean then
    raise exception 'FALHOU 1a: avaliar_empresa deveria ok=true, revelada=false; veio %', v;
  end if;
  raise notice 'PASSOU 1a: profissional avaliou, ainda não revelada';
end $$;

-- Profissional vê a própria enviada na tabela
do $$
declare n int;
begin
  select count(*) into n from public.avaliacoes
  where contratacao_id = '66666666-6666-4666-8666-666666666661';
  if n <> 1 then
    raise exception 'FALHOU 1b: profissional deveria ver a própria avaliação (1), viu %', n;
  end if;
  raise notice 'PASSOU 1b: própria avaliação enviada visível para quem enviou';
end $$;

-- Agora como empresa: nada pode vazar
select set_config('request.jwt.claim.sub',
                  '22222222-2222-4222-8222-222222222222', true);

do $$
declare n int; v_media numeric; v_total int; v_rank_media numeric;
begin
  select count(*) into n from public.avaliacoes
  where contratacao_id = '66666666-6666-4666-8666-666666666661';
  if n <> 0 then
    raise exception 'FALHOU 1c: empresa viu % avaliação(ões) não revelada(s) na tabela', n;
  end if;

  select count(*) into n from public.avaliacoes_empresa_visiveis
  where empresa_id = '44444444-4444-4444-8444-444444444444';
  if n <> 0 then
    raise exception 'FALHOU 1d: avaliacoes_empresa_visiveis vazou % linha(s)', n;
  end if;

  select count(*) into n from public.avaliacoes_visiveis
  where contratacao_id = '66666666-6666-4666-8666-666666666661';
  if n <> 0 then
    raise exception 'FALHOU 1e: avaliacoes_visiveis vazou % linha(s)', n;
  end if;

  select nota_media into v_media from public.empresas
  where id = '44444444-4444-4444-8444-444444444444';
  if v_media is distinct from 0 then
    raise exception 'FALHOU 1f: nota_media da empresa mudou antes da revelação: %', v_media;
  end if;

  select total_avaliacoes, nota_media into v_total, v_rank_media
  from public.empresas_ranking
  where empresa_id = '44444444-4444-4444-8444-444444444444';
  if v_total <> 0 or v_rank_media is distinct from 0 then
    raise exception 'FALHOU 1g: ranking incorporou avaliação não revelada (total %, média %)',
      v_total, v_rank_media;
  end if;

  raise notice 'PASSOU 1c-1g: um lado só não vaza nota/comentário/média/ranking';
end $$;

-- ---------------------------------------------------------------------------
-- Cenário 2: duplicidade e insert direto recusados
-- ---------------------------------------------------------------------------
select set_config('request.jwt.claim.sub',
                  '11111111-1111-4111-8111-111111111111', true);

do $$
declare v jsonb;
begin
  v := public.avaliar_empresa(
    '66666666-6666-4666-8666-666666666661', 5, 'tentativa duplicada');
  if (v->>'ok')::boolean then
    raise exception 'FALHOU 2a: segunda avaliação do mesmo lado foi aceita: %', v;
  end if;
  raise notice 'PASSOU 2a: duplicidade recusada pela RPC (%)', v->>'erro';
end $$;

do $$
begin
  begin
    insert into public.avaliacoes
      (contratacao_id, avaliador_tipo, avaliado_tipo, avaliado_id, nota, comentario)
    values
      ('66666666-6666-4666-8666-666666666661', 'empresa', 'profissional',
       '33333333-3333-4333-8333-333333333333', 5, 'insert direto forjado');
    raise exception 'FALHOU 2b: insert direto em avaliacoes foi aceito';
  exception
    when insufficient_privilege or others then
      if sqlerrm like 'FALHOU%' then raise; end if;
      raise notice 'PASSOU 2b: insert direto recusado (%)', sqlerrm;
  end;
end $$;

-- ---------------------------------------------------------------------------
-- Cenário 3: anon recusado
-- ---------------------------------------------------------------------------
set local role anon;
select set_config('request.jwt.claim.sub', '', true);

do $$
declare n int;
begin
  begin
    select count(*) into n from public.avaliacoes;
    raise exception 'FALHOU 3a: anon leu avaliacoes (% linhas)', n;
  exception
    when insufficient_privilege or others then
      if sqlerrm like 'FALHOU%' then raise; end if;
      raise notice 'PASSOU 3a: anon recusado em avaliacoes (%)', sqlerrm;
  end;

  begin
    select count(*) into n from public.avaliacoes_empresa_visiveis;
    raise exception 'FALHOU 3b: anon leu avaliacoes_empresa_visiveis (% linhas)', n;
  exception
    when insufficient_privilege or others then
      if sqlerrm like 'FALHOU%' then raise; end if;
      raise notice 'PASSOU 3b: anon recusado nas views (%)', sqlerrm;
  end;
end $$;

-- ---------------------------------------------------------------------------
-- Cenário 4: empresa avalia (nota 5) -> revela os dois lados
-- ---------------------------------------------------------------------------
set local role authenticated;
select set_config('request.jwt.claim.sub',
                  '22222222-2222-4222-8222-222222222222', true);

do $$
declare v jsonb; n int; v_media_emp numeric; v_media_prof numeric;
        v_total int; v_rank_media numeric;
begin
  v := public.avaliar_profissional(
    '66666666-6666-4666-8666-666666666661', 5, 'TESTE CEGO — EMPRESA');
  if not (v->>'ok')::boolean or not (v->>'revelada')::boolean then
    raise exception 'FALHOU 4a: avaliar_profissional deveria ok=true, revelada=true; veio %', v;
  end if;

  -- Empresa agora vê as duas na tabela (própria + recebida revelada)
  select count(*) into n from public.avaliacoes
  where contratacao_id = '66666666-6666-4666-8666-666666666661';
  if n <> 2 then
    raise exception 'FALHOU 4b: após dois lados, empresa deveria ver 2, viu %', n;
  end if;

  select count(*) into n from public.avaliacoes_empresa_visiveis
  where empresa_id = '44444444-4444-4444-8444-444444444444';
  if n <> 1 then
    raise exception 'FALHOU 4c: view da empresa deveria ter 1 revelada, tem %', n;
  end if;

  select nota_media into v_media_emp from public.empresas
  where id = '44444444-4444-4444-8444-444444444444';
  select nota_media into v_media_prof from public.profissionais
  where id = '33333333-3333-4333-8333-333333333333';
  if v_media_emp is distinct from 4.00 or v_media_prof is distinct from 5.00 then
    raise exception 'FALHOU 4d: médias após revelação erradas (empresa %, profissional %)',
      v_media_emp, v_media_prof;
  end if;

  select total_avaliacoes, nota_media into v_total, v_rank_media
  from public.empresas_ranking
  where empresa_id = '44444444-4444-4444-8444-444444444444';
  if v_total <> 1 or v_rank_media is distinct from 4.00 then
    raise exception 'FALHOU 4e: ranking após revelação errado (total %, média %)',
      v_total, v_rank_media;
  end if;

  raise notice 'PASSOU 4a-4e: dois lados revelam; médias/ranking atualizam só então';
end $$;

-- ---------------------------------------------------------------------------
-- Cenário 5: 72h com um lado só (contratação 2, nota 2 com justificativa)
-- ---------------------------------------------------------------------------
select set_config('request.jwt.claim.sub',
                  '11111111-1111-4111-8111-111111111111', true);

do $$
declare v jsonb;
begin
  v := public.avaliar_empresa(
    '66666666-6666-4666-8666-666666666662', 2,
    'Justificativa longa o bastante para nota baixa no teste cego.');
  if not (v->>'ok')::boolean or (v->>'revelada')::boolean then
    raise exception 'FALHOU 5a: cenário 72h deveria começar não revelado; veio %', v;
  end if;
  raise notice 'PASSOU 5a: avaliação única registrada, aguardando';
end $$;

-- Simulação da passagem do tempo (só no teste, como dono do banco).
-- Em produção ninguém faz isto: o relógio anda e a view passa a revelar;
-- a média persistida é reconciliada por recalcular_notas_medias_reveladas()
-- (manual ou cron opcional aprovado — ver README das migrations).
reset role;
update public.avaliacoes
set created_at = now() - interval '73 hours'
where contratacao_id = '66666666-6666-4666-8666-666666666662';

-- Força defasagem da média persistida para provar o recálculo geral:
-- média revelada correta da empresa = (4 + 2) / 2 = 3.00.
update public.empresas set nota_media = 0
where id = '44444444-4444-4444-8444-444444444444';

do $$
declare v jsonb; v_media numeric;
begin
  v := public.recalcular_notas_medias_reveladas();
  select nota_media into v_media from public.empresas
  where id = '44444444-4444-4444-8444-444444444444';
  if v_media is distinct from 3.00 then
    raise exception 'FALHOU 5b: recálculo pós-72h deveria dar média 3.00, deu % (retorno %)',
      v_media, v;
  end if;
  raise notice 'PASSOU 5b: recálculo geral reconcilia média revelada por 72h (%)', v;
end $$;

set local role authenticated;
select set_config('request.jwt.claim.sub',
                  '22222222-2222-4222-8222-222222222222', true);

do $$
declare n int; v_total int; v_rank_media numeric;
begin
  select count(*) into n from public.avaliacoes
  where contratacao_id = '66666666-6666-4666-8666-666666666662';
  if n <> 1 then
    raise exception 'FALHOU 5c: após 72h empresa deveria ver a recebida (1), viu %', n;
  end if;

  select total_avaliacoes, nota_media into v_total, v_rank_media
  from public.empresas_ranking
  where empresa_id = '44444444-4444-4444-8444-444444444444';
  if v_total <> 2 or v_rank_media is distinct from 3.00 then
    raise exception 'FALHOU 5d: ranking pós-72h errado (total %, média %)',
      v_total, v_rank_media;
  end if;

  raise notice 'PASSOU 5c-5d: 72h revela na tabela/view/ranking sem o outro lado';
end $$;

-- ---------------------------------------------------------------------------
-- Cenário 6: prazo de avaliação vencido (evento há 80h)
-- ---------------------------------------------------------------------------
select set_config('request.jwt.claim.sub',
                  '11111111-1111-4111-8111-111111111111', true);

do $$
declare v jsonb;
begin
  v := public.avaliar_empresa(
    '66666666-6666-4666-8666-666666666663', 5, 'tarde demais');
  if (v->>'ok')::boolean then
    raise exception 'FALHOU 6: avaliação após 72h do término foi aceita: %', v;
  end if;
  raise notice 'PASSOU 6: prazo de 72h recusou avaliação tardia (%)', v->>'erro';
end $$;

reset role;

-- Nada fica gravado: fixtures e avaliações de teste são desfeitas.
rollback;
