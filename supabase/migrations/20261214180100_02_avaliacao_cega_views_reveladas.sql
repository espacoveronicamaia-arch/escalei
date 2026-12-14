-- Escalei — avaliação cega (2/5): views só com avaliações reveladas
-- Preparado em 2026-12-14. NÃO APLICADO. Ver README para ordem/aplicação.
--
-- Vazamento fechado aqui: na exportação, avaliacoes_empresa_visiveis filtrava
-- só avaliador_tipo='profissional' e avaliado_tipo='empresa', sem exigir os
-- dois lados nem 72h — nota e comentário do profissional apareciam para a
-- empresa na hora (confirmado no teste com dois navegadores). Como
-- empresas_ranking agrega dessa view, média/total/score da empresa também
-- incorporavam avaliação não revelada.
--
-- Contratos preservados (mesmas colunas, mesma ordem, mesmos tipos):
--   avaliacoes_visiveis(id, contratacao_id, avaliador_tipo, avaliado_id,
--                       nota, comentario, created_at)
--   avaliacoes_empresa_visiveis(id, empresa_id, nota, comentario, created_at)
--   empresas_ranking(empresa_id, nome, tipo_estabelecimento, membro_desde,
--                    nota_media, total_avaliacoes, total_contratacoes,
--                    ultima_atividade, atividade_90d, score_ranking)
-- A fórmula/ordenação de empresas_ranking é a mesma da exportação; muda só a
-- fonte de avaliações (agora reveladas). Nenhum critério novo de avaliação.
--
-- security_invoker: mantido FALSE de propósito e explicitado abaixo.
-- Motivo (compatibilidade): com security_invoker=true, a RLS das tabelas-base
-- valeria para quem consulta:
--   - avaliacoes: a policy (migration 03) só libera próprias enviadas +
--     recebidas reveladas + admin; o perfil público de outro profissional/
--     empresa e o ranking deixariam de enxergar avaliações reveladas de
--     terceiros, que é exatamente a superfície de reputação do app;
--   - empresas_ranking lê contratacoes, cuja policy cont_select_envolvidos só
--     libera contratações do próprio usuário: total_contratacoes/atividade
--     passariam a contar só as contratações de quem consulta e o ranking
--     quebraria/divergiria por usuário.
-- Compensação: a própria definição da view é a trava (WHERE revelada, colunas
-- limitadas, sem escrita) e o acesso fica restrito a authenticated SELECT
-- (migration 03 revoga anon/public e qualquer escrita nas views).
-- Ou seja: a view não "contorna" a regra cega; ela a impõe. Quem quiser
-- security_invoker=true no futuro precisa antes redesenhar a policy de
-- avaliacoes para "reveladas legíveis por authenticated" e criar uma fonte
-- agregada de contratações — fora do escopo desta correção.

begin;

-- ---------------------------------------------------------------------------
-- avaliacoes_visiveis: já tinha a regra certa na exportação; recriada com a
-- mesma regra escrita de forma explícita (outro lado OU 72h), exigindo
-- contratação não nula e par de tipos coerente (legado órfão/forjado não
-- vira reputação). count(distinct ...) >= 2 foi trocado por EXISTS do outro
-- tipo: equivalente com a unicidade (contratacao_id, avaliador_tipo) e mais
-- barato usando esse índice.
-- ---------------------------------------------------------------------------
create or replace view public.avaliacoes_visiveis as
select
  av.id,
  av.contratacao_id,
  av.avaliador_tipo,
  av.avaliado_id,
  av.nota,
  av.comentario,
  av.created_at
from public.avaliacoes av
where av.contratacao_id is not null
  and (
    (av.avaliador_tipo = 'profissional' and av.avaliado_tipo = 'empresa')
    or (av.avaliador_tipo = 'empresa' and av.avaliado_tipo = 'profissional')
  )
  and (
    av.created_at <= now() - interval '72 hours'
    or exists (
      select 1
      from public.avaliacoes outra
      where outra.contratacao_id = av.contratacao_id
        and outra.avaliador_tipo <> av.avaliador_tipo
    )
  );

-- ---------------------------------------------------------------------------
-- avaliacoes_empresa_visiveis: mesma regra cega, recorte profissional->empresa.
-- ---------------------------------------------------------------------------
create or replace view public.avaliacoes_empresa_visiveis as
select
  av.id,
  av.avaliado_id as empresa_id,
  av.nota,
  av.comentario,
  av.created_at
from public.avaliacoes av
where av.contratacao_id is not null
  and av.avaliador_tipo = 'profissional'
  and av.avaliado_tipo = 'empresa'
  and (
    av.created_at <= now() - interval '72 hours'
    or exists (
      select 1
      from public.avaliacoes outra
      where outra.contratacao_id = av.contratacao_id
        and outra.avaliador_tipo = 'empresa'
    )
  );

-- ---------------------------------------------------------------------------
-- empresas_ranking: idêntica à exportação, exceto que `aval` agora vem da
-- view corrigida (só reveladas). Cálculo dinâmico: após 72h sem o outro lado,
-- a avaliação entra aqui sozinha na próxima leitura — sem depender de job.
-- (A nota_media persistida em empresas/profissionais é tratada nas
-- migrations 04/05.)
-- ---------------------------------------------------------------------------
create or replace view public.empresas_ranking as
with aval as (
  select
    v.empresa_id,
    count(*)::integer as total_avaliacoes,
    coalesce(avg(v.nota), 0::numeric) as nota_media
  from public.avaliacoes_empresa_visiveis v
  group by v.empresa_id
),
contr as (
  select
    c.empresa_id,
    count(*)::integer as total_contratacoes,
    max(c.created_at) as ultima_atividade,
    (count(*) filter (where c.created_at > now() - interval '90 days'))::integer as atividade_90d
  from public.contratacoes c
  group by c.empresa_id
)
select
  e.id as empresa_id,
  e.nome,
  e.tipo_estabelecimento,
  e.created_at as membro_desde,
  round(coalesce(a.nota_media, 0::numeric), 2) as nota_media,
  coalesce(a.total_avaliacoes, 0) as total_avaliacoes,
  coalesce(c.total_contratacoes, 0) as total_contratacoes,
  c.ultima_atividade,
  coalesce(c.atividade_90d, 0) as atividade_90d,
  round((
    (least(coalesce(a.nota_media, 0::numeric), 5::numeric) * 0.30)::double precision
    + least(ln((coalesce(a.total_avaliacoes, 0) + 1)::double precision)
            / ln(51::double precision) * 5, 5) * 0.25
    + least(ln((coalesce(c.total_contratacoes, 0) + 1)::double precision)
            / ln(101::double precision) * 5, 5) * 0.25
    + (case
         when coalesce(c.atividade_90d, 0) >= 10 then 5.0
         when coalesce(c.atividade_90d, 0) >= 5  then 4.0
         when coalesce(c.atividade_90d, 0) >= 2  then 3.0
         when coalesce(c.atividade_90d, 0) >= 1  then 2.0
         else 0.0
       end * 0.20)
  )::numeric, 2) as score_ranking
from public.empresas e
left join aval  a on a.empresa_id = e.id
left join contr c on c.empresa_id = e.id
order by score_ranking desc, nota_media desc, total_contratacoes desc;

-- Explícito (já era o estado exportado: security_invoker=false nas 3 views).
alter view public.avaliacoes_visiveis         set (security_invoker = false);
alter view public.avaliacoes_empresa_visiveis set (security_invoker = false);
alter view public.empresas_ranking            set (security_invoker = false);

comment on view public.avaliacoes_visiveis is
  'Avaliações reveladas (dois lados ou 72h). Superfície de reputação: SELECT só para authenticated (migration 03).';
comment on view public.avaliacoes_empresa_visiveis is
  'Avaliações profissional->empresa reveladas (dois lados ou 72h). SELECT só para authenticated (migration 03).';
comment on view public.empresas_ranking is
  'Ranking de empresas usando só avaliações reveladas; fórmula igual à exportação de 2026-12-14.';

commit;
