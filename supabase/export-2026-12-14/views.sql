-- Escaleiapp — views exportadas somente leitura em 2026-12-14
-- Definições capturadas do catálogo; não executar como migration sem revisão.

CREATE OR REPLACE VIEW "public"."avaliacoes_empresa_visiveis" AS
SELECT id,
    avaliado_id AS empresa_id,
    nota,
    comentario,
    created_at
   FROM avaliacoes a
  WHERE ((avaliador_tipo = 'profissional'::text) AND (avaliado_tipo = 'empresa'::text));

CREATE OR REPLACE VIEW "public"."avaliacoes_visiveis" AS
SELECT id,
    contratacao_id,
    avaliador_tipo,
    avaliado_id,
    nota,
    comentario,
    created_at
   FROM avaliacoes av
  WHERE ((( SELECT count(DISTINCT a2.avaliador_tipo) AS count
           FROM avaliacoes a2
          WHERE (a2.contratacao_id = av.contratacao_id)) >= 2) OR (created_at < (now() - '72:00:00'::interval)));

CREATE OR REPLACE VIEW "public"."empresas_ranking" AS
WITH aval AS (
         SELECT avaliacoes_empresa_visiveis.empresa_id,
            (count(*))::integer AS total_avaliacoes,
            COALESCE(avg(avaliacoes_empresa_visiveis.nota), (0)::numeric) AS nota_media
           FROM avaliacoes_empresa_visiveis
          GROUP BY avaliacoes_empresa_visiveis.empresa_id
        ), contr AS (
         SELECT contratacoes.empresa_id,
            (count(*))::integer AS total_contratacoes,
            max(contratacoes.created_at) AS ultima_atividade,
            (count(*) FILTER (WHERE (contratacoes.created_at > (now() - '90 days'::interval))))::integer AS atividade_90d
           FROM contratacoes
          GROUP BY contratacoes.empresa_id
        )
 SELECT e.id AS empresa_id,
    e.nome,
    e.tipo_estabelecimento,
    e.created_at AS membro_desde,
    round(COALESCE(a.nota_media, (0)::numeric), 2) AS nota_media,
    COALESCE(a.total_avaliacoes, 0) AS total_avaliacoes,
    COALESCE(c.total_contratacoes, 0) AS total_contratacoes,
    c.ultima_atividade,
    COALESCE(c.atividade_90d, 0) AS atividade_90d,
    round(((((((LEAST(COALESCE(a.nota_media, (0)::numeric), (5)::numeric) * 0.30))::double precision + (LEAST(((ln(((COALESCE(a.total_avaliacoes, 0) + 1))::double precision) / ln((51)::double precision)) * (5)::double precision), (5)::double precision) * (0.25)::double precision)) + (LEAST(((ln(((COALESCE(c.total_contratacoes, 0) + 1))::double precision) / ln((101)::double precision)) * (5)::double precision), (5)::double precision) * (0.25)::double precision)) + ((
        CASE
            WHEN (COALESCE(c.atividade_90d, 0) >= 10) THEN 5.0
            WHEN (COALESCE(c.atividade_90d, 0) >= 5) THEN 4.0
            WHEN (COALESCE(c.atividade_90d, 0) >= 2) THEN 3.0
            WHEN (COALESCE(c.atividade_90d, 0) >= 1) THEN 2.0
            ELSE 0.0
        END * 0.20))::double precision))::numeric, 2) AS score_ranking
   FROM ((empresas e
     LEFT JOIN aval a ON ((a.empresa_id = e.id)))
     LEFT JOIN contr c ON ((c.empresa_id = e.id)))
  ORDER BY (round(((((((LEAST(COALESCE(a.nota_media, (0)::numeric), (5)::numeric) * 0.30))::double precision + (LEAST(((ln(((COALESCE(a.total_avaliacoes, 0) + 1))::double precision) / ln((51)::double precision)) * (5)::double precision), (5)::double precision) * (0.25)::double precision)) + (LEAST(((ln(((COALESCE(c.total_contratacoes, 0) + 1))::double precision) / ln((101)::double precision)) * (5)::double precision), (5)::double precision) * (0.25)::double precision)) + ((
        CASE
            WHEN (COALESCE(c.atividade_90d, 0) >= 10) THEN 5.0
            WHEN (COALESCE(c.atividade_90d, 0) >= 5) THEN 4.0
            WHEN (COALESCE(c.atividade_90d, 0) >= 2) THEN 3.0
            WHEN (COALESCE(c.atividade_90d, 0) >= 1) THEN 2.0
            ELSE 0.0
        END * 0.20))::double precision))::numeric, 2)) DESC, (round(COALESCE(a.nota_media, (0)::numeric), 2)) DESC, COALESCE(c.total_contratacoes, 0) DESC;
