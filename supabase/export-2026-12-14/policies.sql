-- Escaleiapp — policies exportadas somente leitura em 2026-12-14
-- Reconstruídas dos campos do catálogo; conferir policies.json para os valores capturados.

CREATE POLICY "log_insert_autenticado" ON "public"."activity_log"
  AS PERMISSIVE
  FOR INSERT
  TO public
  WITH CHECK ((user_id = auth.uid()));

CREATE POLICY "log_select_proprio" ON "public"."activity_log"
  AS PERMISSIVE
  FOR SELECT
  TO public
  USING ((user_id = auth.uid()));

CREATE POLICY "aval_insert_participante" ON "public"."avaliacoes"
  AS PERMISSIVE
  FOR INSERT
  TO public
  WITH CHECK ((contratacao_id IN ( SELECT c.id
   FROM contratacoes c
  WHERE ((c.profissional_id IN ( SELECT profissionais.id
           FROM profissionais
          WHERE (profissionais.usuario_id = auth.uid()))) OR (c.empresa_id IN ( SELECT empresas.id
           FROM empresas
          WHERE (empresas.usuario_id = auth.uid())))))));

CREATE POLICY "aval_select_cega" ON "public"."avaliacoes"
  AS PERMISSIVE
  FOR SELECT
  TO public
  USING (((contratacao_id IN ( SELECT c.id
   FROM contratacoes c
  WHERE ((c.profissional_id IN ( SELECT profissionais.id
           FROM profissionais
          WHERE (profissionais.usuario_id = auth.uid()))) OR (c.empresa_id IN ( SELECT empresas.id
           FROM empresas
          WHERE (empresas.usuario_id = auth.uid())))))) AND ((( SELECT count(DISTINCT a2.avaliador_tipo) AS count
   FROM avaliacoes a2
  WHERE (a2.contratacao_id = avaliacoes.contratacao_id)) >= 2) OR (created_at < (now() - '72:00:00'::interval)))));

CREATE POLICY "avaliacoes_select_revelado" ON "public"."avaliacoes"
  AS PERMISSIVE
  FOR SELECT
  TO public
  USING (((( SELECT count(DISTINCT a2.avaliador_tipo) AS count
   FROM avaliacoes a2
  WHERE (a2.contratacao_id = avaliacoes.contratacao_id)) >= 2) OR (created_at < (now() - '72:00:00'::interval))));

CREATE POLICY "cand_delete_proprio" ON "public"."candidaturas"
  AS PERMISSIVE
  FOR DELETE
  TO public
  USING (((profissional_id IN ( SELECT profissionais.id
   FROM profissionais
  WHERE (profissionais.usuario_id = auth.uid()))) AND (status IS DISTINCT FROM 'contratado'::text)));

CREATE POLICY "cand_insert_profissional" ON "public"."candidaturas"
  AS PERMISSIVE
  FOR INSERT
  TO public
  WITH CHECK ((profissional_id IN ( SELECT profissionais.id
   FROM profissionais
  WHERE (profissionais.usuario_id = auth.uid()))));

CREATE POLICY "cand_select_envolvidos" ON "public"."candidaturas"
  AS PERMISSIVE
  FOR SELECT
  TO public
  USING (((profissional_id IN ( SELECT profissionais.id
   FROM profissionais
  WHERE (profissionais.usuario_id = auth.uid()))) OR (vaga_id IN ( SELECT v.id
   FROM (vagas v
     JOIN empresas e ON ((e.id = v.empresa_id)))
  WHERE (e.usuario_id = auth.uid())))));

CREATE POLICY "cand_update_envolvidos" ON "public"."candidaturas"
  AS PERMISSIVE
  FOR UPDATE
  TO public
  USING (((profissional_id IN ( SELECT profissionais.id
   FROM profissionais
  WHERE (profissionais.usuario_id = auth.uid()))) OR (vaga_id IN ( SELECT v.id
   FROM (vagas v
     JOIN empresas e ON ((e.id = v.empresa_id)))
  WHERE (e.usuario_id = auth.uid())))))
  WITH CHECK (((profissional_id IN ( SELECT profissionais.id
   FROM profissionais
  WHERE (profissionais.usuario_id = auth.uid()))) OR (vaga_id IN ( SELECT v.id
   FROM (vagas v
     JOIN empresas e ON ((e.id = v.empresa_id)))
  WHERE (e.usuario_id = auth.uid())))));

CREATE POLICY "cont_insert_empresa" ON "public"."contratacoes"
  AS PERMISSIVE
  FOR INSERT
  TO public
  WITH CHECK ((empresa_id IN ( SELECT empresas.id
   FROM empresas
  WHERE (empresas.usuario_id = auth.uid()))));

CREATE POLICY "cont_select_envolvidos" ON "public"."contratacoes"
  AS PERMISSIVE
  FOR SELECT
  TO public
  USING (((profissional_id IN ( SELECT profissionais.id
   FROM profissionais
  WHERE (profissionais.usuario_id = auth.uid()))) OR (empresa_id IN ( SELECT empresas.id
   FROM empresas
  WHERE (empresas.usuario_id = auth.uid())))));

CREATE POLICY "cont_update_empresa" ON "public"."contratacoes"
  AS PERMISSIVE
  FOR UPDATE
  TO public
  USING ((empresa_id IN ( SELECT empresas.id
   FROM empresas
  WHERE (empresas.usuario_id = auth.uid()))))
  WITH CHECK ((empresa_id IN ( SELECT empresas.id
   FROM empresas
  WHERE (empresas.usuario_id = auth.uid()))));

CREATE POLICY "cont_update_profissional" ON "public"."contratacoes"
  AS PERMISSIVE
  FOR UPDATE
  TO public
  USING ((profissional_id IN ( SELECT profissionais.id
   FROM profissionais
  WHERE (profissionais.usuario_id = auth.uid()))))
  WITH CHECK (((profissional_id IN ( SELECT profissionais.id
   FROM profissionais
  WHERE (profissionais.usuario_id = auth.uid()))) AND (status = ANY (ARRAY['confirmado'::text, 'recusado'::text, 'desistiu'::text]))));

CREATE POLICY "disputa_insert_proprio" ON "public"."disputas_falta"
  AS PERMISSIVE
  FOR INSERT
  TO public
  WITH CHECK ((profissional_id IN ( SELECT profissionais.id
   FROM profissionais
  WHERE (profissionais.usuario_id = auth.uid()))));

CREATE POLICY "disputa_select_admin" ON "public"."disputas_falta"
  AS PERMISSIVE
  FOR SELECT
  TO public
  USING (is_admin());

CREATE POLICY "disputa_select_proprio" ON "public"."disputas_falta"
  AS PERMISSIVE
  FOR SELECT
  TO public
  USING ((profissional_id IN ( SELECT profissionais.id
   FROM profissionais
  WHERE (profissionais.usuario_id = auth.uid()))));

CREATE POLICY "disputa_update_admin" ON "public"."disputas_falta"
  AS PERMISSIVE
  FOR UPDATE
  TO public
  USING (is_admin())
  WITH CHECK (is_admin());

CREATE POLICY "emp_insert_proprio" ON "public"."empresas"
  AS PERMISSIVE
  FOR INSERT
  TO public
  WITH CHECK ((usuario_id = auth.uid()));

CREATE POLICY "emp_select_publico" ON "public"."empresas"
  AS PERMISSIVE
  FOR SELECT
  TO public
  USING (true);

CREATE POLICY "emp_update_proprio" ON "public"."empresas"
  AS PERMISSIVE
  FOR UPDATE
  TO public
  USING ((usuario_id = auth.uid()))
  WITH CHECK ((usuario_id = auth.uid()));

CREATE POLICY "eventos_delete_empresa" ON "public"."eventos"
  AS PERMISSIVE
  FOR DELETE
  TO public
  USING ((empresa_id IN ( SELECT empresas.id
   FROM empresas
  WHERE (empresas.usuario_id = auth.uid()))));

CREATE POLICY "eventos_insert_empresa" ON "public"."eventos"
  AS PERMISSIVE
  FOR INSERT
  TO public
  WITH CHECK ((empresa_id IN ( SELECT empresas.id
   FROM empresas
  WHERE (empresas.usuario_id = auth.uid()))));

CREATE POLICY "eventos_select_publico" ON "public"."eventos"
  AS PERMISSIVE
  FOR SELECT
  TO public
  USING (true);

CREATE POLICY "eventos_update_empresa" ON "public"."eventos"
  AS PERMISSIVE
  FOR UPDATE
  TO public
  USING ((empresa_id IN ( SELECT empresas.id
   FROM empresas
  WHERE (empresas.usuario_id = auth.uid()))))
  WITH CHECK ((empresa_id IN ( SELECT empresas.id
   FROM empresas
  WHERE (empresas.usuario_id = auth.uid()))));

CREATE POLICY "faltas_insert_empresa" ON "public"."faltas"
  AS PERMISSIVE
  FOR INSERT
  TO public
  WITH CHECK (((registrado_por_id = auth.uid()) AND (vaga_id IN ( SELECT v.id
   FROM (vagas v
     JOIN empresas e ON ((e.id = v.empresa_id)))
  WHERE (e.usuario_id = auth.uid())))));

CREATE POLICY "faltas_select_admin" ON "public"."faltas"
  AS PERMISSIVE
  FOR SELECT
  TO public
  USING (is_admin());

CREATE POLICY "faltas_select_envolvidos" ON "public"."faltas"
  AS PERMISSIVE
  FOR SELECT
  TO public
  USING (((profissional_id IN ( SELECT profissionais.id
   FROM profissionais
  WHERE (profissionais.usuario_id = auth.uid()))) OR (vaga_id IN ( SELECT v.id
   FROM (vagas v
     JOIN empresas e ON ((e.id = v.empresa_id)))
  WHERE (e.usuario_id = auth.uid())))));

CREATE POLICY "lc_insert_proprio" ON "public"."links_convite"
  AS PERMISSIVE
  FOR INSERT
  TO public
  WITH CHECK ((criado_por = auth.uid()));

CREATE POLICY "lc_select_proprio" ON "public"."links_convite"
  AS PERMISSIVE
  FOR SELECT
  TO public
  USING ((criado_por = auth.uid()));

CREATE POLICY "lc_select_token" ON "public"."links_convite"
  AS PERMISSIVE
  FOR SELECT
  TO public
  USING ((ativo = true));

CREATE POLICY "notif_delete" ON "public"."notificacoes"
  AS PERMISSIVE
  FOR DELETE
  TO public
  USING ((usuario_id = auth.uid()));

CREATE POLICY "notif_select" ON "public"."notificacoes"
  AS PERMISSIVE
  FOR SELECT
  TO public
  USING ((usuario_id = auth.uid()));

CREATE POLICY "notif_update" ON "public"."notificacoes"
  AS PERMISSIVE
  FOR UPDATE
  TO public
  USING ((usuario_id = auth.uid()));

CREATE POLICY "prof_insert_proprio" ON "public"."profissionais"
  AS PERMISSIVE
  FOR INSERT
  TO public
  WITH CHECK ((usuario_id = auth.uid()));

CREATE POLICY "prof_select_publico" ON "public"."profissionais"
  AS PERMISSIVE
  FOR SELECT
  TO public
  USING (true);

CREATE POLICY "prof_update_proprio" ON "public"."profissionais"
  AS PERMISSIVE
  FOR UPDATE
  TO public
  USING ((usuario_id = auth.uid()))
  WITH CHECK ((usuario_id = auth.uid()));

CREATE POLICY "usuarios_insert_proprio" ON "public"."usuarios"
  AS PERMISSIVE
  FOR INSERT
  TO public
  WITH CHECK ((id = auth.uid()));

CREATE POLICY "usuarios_select_proprio" ON "public"."usuarios"
  AS PERMISSIVE
  FOR SELECT
  TO public
  USING ((id = auth.uid()));

CREATE POLICY "usuarios_update_proprio" ON "public"."usuarios"
  AS PERMISSIVE
  FOR UPDATE
  TO public
  USING ((id = auth.uid()))
  WITH CHECK ((id = auth.uid()));

CREATE POLICY "vagas_delete_empresa" ON "public"."vagas"
  AS PERMISSIVE
  FOR DELETE
  TO public
  USING ((empresa_id IN ( SELECT empresas.id
   FROM empresas
  WHERE (empresas.usuario_id = auth.uid()))));

CREATE POLICY "vagas_insert_empresa" ON "public"."vagas"
  AS PERMISSIVE
  FOR INSERT
  TO public
  WITH CHECK ((empresa_id IN ( SELECT empresas.id
   FROM empresas
  WHERE (empresas.usuario_id = auth.uid()))));

CREATE POLICY "vagas_select" ON "public"."vagas"
  AS PERMISSIVE
  FOR SELECT
  TO public
  USING (((status = 'ativa'::text) OR (empresa_id IN ( SELECT empresas.id
   FROM empresas
  WHERE (empresas.usuario_id = auth.uid()))) OR (id IN ( SELECT contratacoes.vaga_id
   FROM contratacoes
  WHERE (contratacoes.profissional_id IN ( SELECT profissionais.id
           FROM profissionais
          WHERE (profissionais.usuario_id = auth.uid())))))));

CREATE POLICY "vagas_select_admin" ON "public"."vagas"
  AS PERMISSIVE
  FOR SELECT
  TO public
  USING (is_admin());

CREATE POLICY "vagas_update_empresa" ON "public"."vagas"
  AS PERMISSIVE
  FOR UPDATE
  TO public
  USING ((empresa_id IN ( SELECT empresas.id
   FROM empresas
  WHERE (empresas.usuario_id = auth.uid()))))
  WITH CHECK ((empresa_id IN ( SELECT empresas.id
   FROM empresas
  WHERE (empresas.usuario_id = auth.uid()))));

CREATE POLICY "avatar_update_proprio" ON "storage"."objects"
  AS PERMISSIVE
  FOR UPDATE
  TO public
  USING (((bucket_id = 'avatars'::text) AND ((auth.uid())::text = (storage.foldername(name))[1])));

CREATE POLICY "avatar_upload_proprio" ON "storage"."objects"
  AS PERMISSIVE
  FOR INSERT
  TO public
  WITH CHECK (((bucket_id = 'avatars'::text) AND ((auth.uid())::text = (storage.foldername(name))[1])));
