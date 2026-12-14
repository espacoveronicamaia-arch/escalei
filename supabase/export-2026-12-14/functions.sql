-- Escaleiapp — funções public exportadas somente leitura em 2026-12-14
-- Definições literais retornadas por pg_get_functiondef; não executar como migration sem revisão.

-- _aplicar_falta(p_vaga_id uuid, p_profissional_id uuid, p_registrado_por text, p_registrado_por_id uuid)
CREATE OR REPLACE FUNCTION public._aplicar_falta(p_vaga_id uuid, p_profissional_id uuid, p_registrado_por text, p_registrado_por_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_prof_nome    text;
  v_total_faltas int;
  v_total_vagas  int;
  v_confirmados  int;
BEGIN
  -- Ativa o selo interno (vale só nesta transação)
  PERFORM set_config('app.bypass_protecao', 'on', true);

  SELECT nome INTO v_prof_nome FROM profissionais WHERE id = p_profissional_id;

  -- Registra a falta (1 por vaga/profissional)
  INSERT INTO faltas (vaga_id, profissional_id, profissional_nome, registrado_por, registrado_por_id)
  VALUES (p_vaga_id, p_profissional_id, v_prof_nome, p_registrado_por, p_registrado_por_id)
  ON CONFLICT (vaga_id, profissional_id) DO NOTHING;

  -- Conta faltas dos últimos 90 dias (janela móvel)
  SELECT COUNT(*) INTO v_total_faltas
  FROM faltas
  WHERE profissional_id = p_profissional_id
    AND created_at > now() - interval '90 days';

  -- Aplica a régua
  IF v_total_faltas >= 4 THEN
    UPDATE profissionais SET banido = true, bloqueado_ate = NULL WHERE id = p_profissional_id;
  ELSIF v_total_faltas = 3 THEN
    UPDATE profissionais SET bloqueado_ate = now() + interval '30 days', banido = false WHERE id = p_profissional_id;
  ELSIF v_total_faltas = 2 THEN
    UPDATE profissionais SET bloqueado_ate = now() + interval '21 days', banido = false WHERE id = p_profissional_id;
  ELSE
    UPDATE profissionais SET bloqueado_ate = now() + interval '7 days', banido = false WHERE id = p_profissional_id;
  END IF;

  -- Reabre a vaga se ainda há espaço
  SELECT total_vagas INTO v_total_vagas FROM vagas WHERE id = p_vaga_id;
  SELECT COUNT(*) INTO v_confirmados FROM contratacoes WHERE vaga_id = p_vaga_id AND status = 'confirmado';
  IF v_confirmados < v_total_vagas THEN
    UPDATE vagas SET status = 'ativa' WHERE id = p_vaga_id AND status <> 'ativa';
  END IF;

  -- Desativa o selo
  PERFORM set_config('app.bypass_protecao', 'off', true);

  RETURN jsonb_build_object(
    'ok', true,
    'total_faltas', v_total_faltas,
    'profissional_id', p_profissional_id,
    'banido', v_total_faltas >= 4
  );
END;
$function$;

-- aceitar_convite(p_contratacao_id uuid)
CREATE OR REPLACE FUNCTION public.aceitar_convite(p_contratacao_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_profissional_id  uuid;
  v_prof_user_id     uuid;
  v_vaga_id          uuid;
  v_vagas_total      int;
  v_confirmados      int;
  v_em_outro         int;
  v_banido           boolean;
  v_bloq             timestamptz;
  v_agora            timestamptz := now();
BEGIN
  SELECT c.profissional_id, p.usuario_id, c.vaga_id
    INTO v_profissional_id, v_prof_user_id, v_vaga_id
  FROM contratacoes c JOIN profissionais p ON p.id = c.profissional_id
  WHERE c.id = p_contratacao_id AND c.status = 'convite';

  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Convite não encontrado ou já processado');
  END IF;

  IF v_prof_user_id <> auth.uid() THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Sem permissão');
  END IF;

  SELECT banido, bloqueado_ate INTO v_banido, v_bloq
  FROM profissionais WHERE id = v_profissional_id;

  IF v_banido = true THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Sua conta está banida da plataforma');
  END IF;
  IF v_bloq IS NOT NULL AND v_bloq > v_agora THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Sua conta está temporariamente bloqueada');
  END IF;

  SELECT COUNT(*) INTO v_em_outro
  FROM contratacoes c2 JOIN vagas v2 ON v2.id = c2.vaga_id
  WHERE c2.profissional_id = v_profissional_id
    AND c2.status = 'confirmado' AND c2.vaga_id <> v_vaga_id
    AND v2.hora_termino > v_agora;

  IF v_em_outro > 0 THEN
    RETURN jsonb_build_object('ok', false,
      'erro', 'Você já está confirmado em outro evento no mesmo período');
  END IF;

  SELECT total_vagas INTO v_vagas_total FROM vagas WHERE id = v_vaga_id FOR UPDATE;

  SELECT COUNT(*) INTO v_confirmados
  FROM contratacoes WHERE vaga_id = v_vaga_id AND status = 'confirmado';

  IF v_confirmados >= v_vagas_total THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Vaga já está completa');
  END IF;

  UPDATE contratacoes SET status = 'confirmado' WHERE id = p_contratacao_id;

  UPDATE candidaturas SET status = 'contratado'
  WHERE vaga_id = v_vaga_id AND profissional_id = v_profissional_id;

  SELECT COUNT(*) INTO v_confirmados
  FROM contratacoes WHERE vaga_id = v_vaga_id AND status = 'confirmado';

  IF v_confirmados >= v_vagas_total THEN
    UPDATE vagas SET status = 'encerrada' WHERE id = v_vaga_id;
  END IF;

  RETURN jsonb_build_object('ok', true);
END;
$function$;

-- aprovar_profissional(p_prof_id uuid)
CREATE OR REPLACE FUNCTION public.aprovar_profissional(p_prof_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_email text;
BEGIN
  SELECT email INTO v_email FROM auth.users WHERE id = auth.uid();
  IF v_email IS NULL OR v_email != 'escalei.adm@gmail.com' THEN
    RAISE EXCEPTION 'Acesso restrito ao admin.';
  END IF;

  PERFORM set_config('app.bypass_protecao', 'on', true);
  UPDATE public.profissionais
    SET aprovado = true,
        reprovado_em = NULL  -- limpa caso tenha sido reprovado antes
    WHERE id = p_prof_id;
  PERFORM set_config('app.bypass_protecao', 'off', true);

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Profissional não encontrado.';
  END IF;

  RETURN jsonb_build_object('ok', true);
END;
$function$;

-- atualizar_contratados_count()
CREATE OR REPLACE FUNCTION public.atualizar_contratados_count()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  UPDATE public.vagas
  SET contratados_confirmados = (
    SELECT COUNT(*) FROM public.contratacoes
    WHERE vaga_id = COALESCE(NEW.vaga_id, OLD.vaga_id)
    AND status = 'confirmado'
  )
  WHERE id = COALESCE(NEW.vaga_id, OLD.vaga_id);

  -- Encerra a vaga automaticamente quando todas as vagas confirmadas estão preenchidas
  UPDATE public.vagas
  SET status = 'encerrada'
  WHERE id = COALESCE(NEW.vaga_id, OLD.vaga_id)
    AND status = 'ativa'
    AND contratados_confirmados >= total_vagas;

  RETURN COALESCE(NEW, OLD);
END;
$function$;

-- avaliar_empresa(p_contratacao_id uuid, p_nota numeric, p_comentario text)
CREATE OR REPLACE FUNCTION public.avaliar_empresa(p_contratacao_id uuid, p_nota numeric, p_comentario text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_profissional_id uuid;
  v_prof_user_id    uuid;
  v_empresa_id      uuid;
  v_vaga_hora_fim   timestamptz;
  v_ja_avaliou      int;
BEGIN
  -- Verifica que a contratação pertence ao profissional caller
  SELECT p.id, p.usuario_id, e.id, v.hora_termino
    INTO v_profissional_id, v_prof_user_id, v_empresa_id, v_vaga_hora_fim
  FROM contratacoes c
  JOIN profissionais p ON p.id = c.profissional_id
  JOIN vagas v ON v.id = c.vaga_id
  JOIN empresas e ON e.id = v.empresa_id
  WHERE c.id = p_contratacao_id AND c.status = 'confirmado';

  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Contratação não encontrada');
  END IF;

  IF v_prof_user_id <> auth.uid() THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Sem permissão');
  END IF;

  -- Só pode avaliar após o evento terminar
  IF v_vaga_hora_fim > now() THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'O evento ainda não encerrou');
  END IF;

  -- Validação NPS: nota ≤ 2 exige comentário com mínimo 30 chars
  IF p_nota <= 2 AND (p_comentario IS NULL OR length(trim(p_comentario)) < 30) THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Notas baixas exigem um comentário de pelo menos 30 caracteres explicando o motivo');
  END IF;

  -- Verifica se já avaliou esta empresa nesta contratação
  SELECT COUNT(*) INTO v_ja_avaliou
  FROM avaliacoes
  WHERE contratacao_id = p_contratacao_id
    AND avaliador_tipo = 'profissional'
    AND avaliado_tipo = 'empresa';

  IF v_ja_avaliou > 0 THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Você já avaliou esta empresa');
  END IF;

  -- Insere avaliação
  INSERT INTO avaliacoes (contratacao_id, avaliador_tipo, avaliado_tipo, avaliado_id, nota, comentario)
  VALUES (p_contratacao_id, 'profissional', 'empresa', v_empresa_id, p_nota, p_comentario);

  -- Recalcula nota_media da empresa
  UPDATE empresas
  SET nota_media = (
    SELECT ROUND(AVG(a.nota)::numeric, 1)
    FROM avaliacoes a
    WHERE a.avaliado_id = v_empresa_id
      AND a.avaliador_tipo = 'profissional'
      AND a.avaliado_tipo = 'empresa'
  )
  WHERE id = v_empresa_id;

  RETURN jsonb_build_object('ok', true);
END;
$function$;

-- cancelar_participacao(p_contratacao_id uuid)
CREATE OR REPLACE FUNCTION public.cancelar_participacao(p_contratacao_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_prof_id     uuid;
  v_prof_user   uuid;
  v_vaga_id     uuid;
  v_status      text;
  v_data_evento timestamptz;
  v_horas       numeric;
  v_falta       jsonb;
BEGIN
  SELECT c.profissional_id, p.usuario_id, c.vaga_id, c.status, v.data_evento
    INTO v_prof_id, v_prof_user, v_vaga_id, v_status, v_data_evento
  FROM contratacoes c
  JOIN profissionais p ON p.id = c.profissional_id
  JOIN vagas v ON v.id = c.vaga_id
  WHERE c.id = p_contratacao_id;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Participação não encontrada');
  END IF;

  IF v_prof_user <> auth.uid() THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Sem permissão');
  END IF;

  IF v_status <> 'confirmado' THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Esta participação não está ativa');
  END IF;

  v_horas := EXTRACT(EPOCH FROM (v_data_evento - now())) / 3600;

  IF v_horas < 0 THEN
    RETURN jsonb_build_object('ok', false, 'erro',
      'O evento já começou. Não é possível cancelar por aqui.');
  END IF;

  -- Contratação vira 'desistiu' (trigger reabre a vaga automaticamente)
  UPDATE contratacoes SET status = 'desistiu' WHERE id = p_contratacao_id;

  -- Candidatura também sai de 'contratado' → 'desistiu' em TODOS os casos
  -- ('desistiu' é o valor permitido pelo constraint; 'cancelado' não existe)
  UPDATE candidaturas SET status = 'desistiu'
  WHERE vaga_id = v_vaga_id AND profissional_id = v_prof_id;

  -- < 24h → FALTA (bloqueio pela régua)
  IF v_horas < 24 THEN
    v_falta := public._aplicar_falta(v_vaga_id, v_prof_id, 'Cancelamento <24h', auth.uid());
    RETURN jsonb_build_object('ok', true, 'penalidade', 'falta',
      'total_faltas', v_falta->'total_faltas', 'banido', v_falta->'banido');

  -- 24–72h → ADVERTÊNCIA (sem bloqueio)
  ELSIF v_horas < 72 THEN
    RETURN jsonb_build_object('ok', true, 'penalidade', 'advertencia');

  -- > 72h → SEM PENALIDADE
  ELSE
    RETURN jsonb_build_object('ok', true, 'penalidade', 'nenhuma');
  END IF;
END;
$function$;

-- check_candidaturas_limit()
CREATE OR REPLACE FUNCTION public.check_candidaturas_limit()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
DECLARE
  v_banido         boolean;
  v_bloq           timestamptz;
  v_dias_restantes int;
BEGIN
  SELECT banido, bloqueado_ate INTO v_banido, v_bloq
  FROM profissionais WHERE id = NEW.profissional_id;

  IF v_banido = true THEN
    RAISE EXCEPTION 'Profissional banido permanentemente da plataforma.'
      USING ERRCODE = 'P0001';
  END IF;

  IF v_bloq IS NOT NULL AND v_bloq > now() THEN
    v_dias_restantes := CEIL(EXTRACT(EPOCH FROM (v_bloq - now())) / 86400);
    RAISE EXCEPTION 'Profissional bloqueado por mais % dia(s).', v_dias_restantes
      USING ERRCODE = 'P0001';
  END IF;

  IF (
    SELECT COUNT(*) FROM candidaturas
    WHERE profissional_id = NEW.profissional_id AND status = 'aguardando'
  ) >= 3 THEN
    RAISE EXCEPTION 'Limite de 3 candidaturas simultâneas atingido.'
      USING ERRCODE = 'P0001';
  END IF;

  RETURN NEW;
END;
$function$;

-- contestar_falta(p_falta_id uuid, p_motivo text)
CREATE OR REPLACE FUNCTION public.contestar_falta(p_falta_id uuid, p_motivo text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_profissional_id uuid;
  v_falta_prof_id   uuid;
BEGIN
  -- Pega profissional_id do caller
  SELECT id INTO v_profissional_id
  FROM profissionais WHERE usuario_id = auth.uid();

  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Perfil profissional não encontrado');
  END IF;

  -- Verifica que a falta pertence a este profissional
  SELECT profissional_id INTO v_falta_prof_id
  FROM faltas WHERE id = p_falta_id;

  IF NOT FOUND OR v_falta_prof_id <> v_profissional_id THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Falta não encontrada ou sem permissão');
  END IF;

  -- Insere disputa (ignora duplicata silenciosamente)
  INSERT INTO public.disputas_falta (falta_id, profissional_id, motivo)
  VALUES (p_falta_id, v_profissional_id, p_motivo)
  ON CONFLICT (falta_id, profissional_id) DO NOTHING;

  RETURN jsonb_build_object('ok', true);
END;
$function$;

-- contratar(p_vaga_id uuid, p_profissional_id uuid)
CREATE OR REPLACE FUNCTION public.contratar(p_vaga_id uuid, p_profissional_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_empresa_id       uuid;
  v_empresa_user_id  uuid;
  v_vagas_total      int;
  v_confirmados      int;
  v_cont_id          uuid;
  v_em_outro         int;
  v_banido           boolean;
  v_bloq             timestamptz;
  v_agora            timestamptz := now();
BEGIN
  SELECT e.id, e.usuario_id, v.total_vagas
    INTO v_empresa_id, v_empresa_user_id, v_vagas_total
  FROM vagas v JOIN empresas e ON e.id = v.empresa_id
  WHERE v.id = p_vaga_id;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Vaga não encontrada');
  END IF;

  IF v_empresa_user_id <> auth.uid() THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Sem permissão para esta vaga');
  END IF;

  SELECT banido, bloqueado_ate INTO v_banido, v_bloq
  FROM profissionais WHERE id = p_profissional_id;

  IF v_banido = true THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Profissional está banido da plataforma');
  END IF;
  IF v_bloq IS NOT NULL AND v_bloq > v_agora THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Profissional está temporariamente bloqueado');
  END IF;

  SELECT COUNT(*) INTO v_em_outro
  FROM contratacoes c JOIN vagas v2 ON v2.id = c.vaga_id
  WHERE c.profissional_id = p_profissional_id
    AND c.status = 'confirmado' AND c.vaga_id <> p_vaga_id
    AND v2.hora_termino > v_agora;

  IF v_em_outro > 0 THEN
    RETURN jsonb_build_object('ok', false, 'erro',
      'Profissional já confirmado em outro evento futuro', 'ja_confirmado_outro', true);
  END IF;

  PERFORM id FROM vagas WHERE id = p_vaga_id FOR UPDATE;

  SELECT COUNT(*) INTO v_confirmados
  FROM contratacoes WHERE vaga_id = p_vaga_id AND status = 'confirmado';

  IF v_confirmados >= v_vagas_total THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Vaga já está completa');
  END IF;

  SELECT id INTO v_cont_id
  FROM contratacoes WHERE vaga_id = p_vaga_id AND profissional_id = p_profissional_id;

  IF FOUND THEN
    UPDATE contratacoes SET status = 'confirmado', empresa_id = v_empresa_id WHERE id = v_cont_id;
  ELSE
    INSERT INTO contratacoes (vaga_id, profissional_id, empresa_id, status)
    VALUES (p_vaga_id, p_profissional_id, v_empresa_id, 'confirmado')
    RETURNING id INTO v_cont_id;
  END IF;

  UPDATE candidaturas SET status = 'contratado'
  WHERE vaga_id = p_vaga_id AND profissional_id = p_profissional_id;

  SELECT COUNT(*) INTO v_confirmados
  FROM contratacoes WHERE vaga_id = p_vaga_id AND status = 'confirmado';

  IF v_confirmados >= v_vagas_total THEN
    UPDATE vagas SET status = 'encerrada' WHERE id = p_vaga_id;
  END IF;

  RETURN jsonb_build_object('ok', true, 'contratacao_id', v_cont_id);
END;
$function$;

-- criar_disputa_falta(p_falta_id uuid, p_motivo text)
CREATE OR REPLACE FUNCTION public.criar_disputa_falta(p_falta_id uuid, p_motivo text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_user            uuid := auth.uid();
  v_prof_id         uuid;
  v_falta_prof      uuid;
  v_falta_created   timestamptz;
  v_falta_revogada  timestamptz;
  v_disputa_id      uuid;
  v_existe          int;
BEGIN
  IF v_user IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Sessão inválida');
  END IF;

  IF p_motivo IS NULL OR length(trim(p_motivo)) < 10 THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Explique o que aconteceu em pelo menos 10 caracteres');
  END IF;

  IF length(p_motivo) > 2000 THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Motivo muito longo (máximo 2000 caracteres)');
  END IF;

  -- Identifica o profissional logado
  SELECT id INTO v_prof_id FROM profissionais WHERE usuario_id = v_user;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Apenas profissionais podem contestar faltas');
  END IF;

  -- Carrega a falta e valida ownership
  SELECT profissional_id, created_at, revogada_em
    INTO v_falta_prof, v_falta_created, v_falta_revogada
    FROM faltas WHERE id = p_falta_id;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Falta não encontrada');
  END IF;

  IF v_falta_prof <> v_prof_id THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Esta falta não é sua');
  END IF;

  IF v_falta_revogada IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Esta falta já foi revogada');
  END IF;

  -- Prazo de 30 dias após a falta
  IF v_falta_created < now() - interval '30 days' THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Prazo para contestar expirou (30 dias após a falta)');
  END IF;

  -- Garante que não há outra disputa pendente pra mesma falta
  SELECT COUNT(*) INTO v_existe
    FROM disputas_falta
   WHERE falta_id = p_falta_id AND status = 'pendente';

  IF v_existe > 0 THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Já existe uma disputa pendente para esta falta');
  END IF;

  -- Cria a disputa
  INSERT INTO disputas_falta (falta_id, profissional_id, motivo, status)
  VALUES (p_falta_id, v_prof_id, trim(p_motivo), 'pendente')
  RETURNING id INTO v_disputa_id;

  RETURN jsonb_build_object('ok', true, 'disputa_id', v_disputa_id);
END;
$function$;

-- expirar_convites_vencidos()
CREATE OR REPLACE FUNCTION public.expirar_convites_vencidos()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_convite           RECORD;
  v_prior_expirados   int;
  v_total             int := 0;
  v_com_falta         int := 0;
  v_aplica_res        jsonb;
BEGIN
  PERFORM set_config('app.bypass_protecao', 'on', true);

  FOR v_convite IN
    SELECT
      c.id                        AS contratacao_id,
      c.profissional_id           AS prof_id,
      c.vaga_id                   AS vaga_id,
      c.empresa_id                AS empresa_id,
      v.titulo                    AS vaga_titulo,
      v.data_evento               AS vaga_inicio,
      p.usuario_id                AS prof_user_id,
      p.nome                      AS prof_nome,
      e.usuario_id                AS empresa_user_id,
      e.nome                      AS empresa_nome
    FROM contratacoes c
    JOIN vagas       v ON v.id = c.vaga_id
    JOIN profissionais p ON p.id = c.profissional_id
    JOIN empresas    e ON e.id = c.empresa_id
    WHERE c.status = 'convite'
      AND v.data_evento - interval '72 hours' <= now()
      AND v.data_evento > now()  -- evento ainda não começou
  LOOP
    v_total := v_total + 1;

    -- Marca o convite como expirado
    UPDATE contratacoes
       SET status      = 'expirado',
           expirado_em = now()
     WHERE id = v_convite.contratacao_id;

    -- Conta expirações prévias do prof em 90d (não conta a atual)
    SELECT COUNT(*) INTO v_prior_expirados
      FROM contratacoes
     WHERE profissional_id = v_convite.prof_id
       AND status = 'expirado'
       AND expirado_em > now() - interval '90 days'
       AND id <> v_convite.contratacao_id;

    IF v_prior_expirados >= 1 THEN
      -- 2ª ou mais expiração em 90d => aplica falta cheia via helper
      v_com_falta := v_com_falta + 1;
      v_aplica_res := public._aplicar_falta(
        v_convite.vaga_id,
        v_convite.prof_id,
        'sistema',
        NULL
      );

      PERFORM public.inserir_notificacao(
        v_convite.prof_user_id,
        'Convite expirou — falta aplicada',
        'Você não respondeu ao convite de ' || COALESCE(v_convite.empresa_nome,'a empresa') ||
        ' para "' || COALESCE(v_convite.vaga_titulo,'a vaga') ||
        '". É sua 2ª expiração em 90 dias e gerou uma falta com bloqueio.',
        '⚠️'
      );
    ELSE
      -- 1ª expiração em 90d => só aviso preventivo
      PERFORM public.inserir_notificacao(
        v_convite.prof_user_id,
        'Convite expirou — atenção',
        'Você não respondeu ao convite de ' || COALESCE(v_convite.empresa_nome,'a empresa') ||
        ' para "' || COALESCE(v_convite.vaga_titulo,'a vaga') ||
        '" a tempo. A próxima expiração em 90 dias vai gerar uma falta.',
        '⏰'
      );
    END IF;

    -- Notifica a empresa em ambos os casos
    PERFORM public.inserir_notificacao(
      v_convite.empresa_user_id,
      'Convite expirou sem resposta',
      'Seu convite para ' || COALESCE(v_convite.prof_nome,'o profissional') ||
      ' (vaga "' || COALESCE(v_convite.vaga_titulo,'sem título') ||
      '") expirou. Considere convidar outro profissional.',
      '⏰'
    );
  END LOOP;

  PERFORM set_config('app.bypass_protecao', 'off', true);

  RETURN jsonb_build_object(
    'ok', true,
    'total_expirados', v_total,
    'com_falta', v_com_falta
  );
END;
$function$;

-- gerar_link_convite(p_vaga_id uuid)
CREATE OR REPLACE FUNCTION public.gerar_link_convite(p_vaga_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_empresa_id      uuid;
  v_empresa_user_id uuid;
  v_token           text;
  v_link_id         uuid;
BEGIN
  SELECT e.id, e.usuario_id INTO v_empresa_id, v_empresa_user_id
  FROM vagas v
  JOIN empresas e ON e.id = v.empresa_id
  WHERE v.id = p_vaga_id;

  IF NOT FOUND OR v_empresa_user_id <> auth.uid() THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Sem permissão para esta vaga');
  END IF;

  -- Reutiliza link ativo existente se houver
  SELECT token INTO v_token
  FROM links_convite
  WHERE vaga_id = p_vaga_id AND ativo = true AND criado_por = auth.uid()
  LIMIT 1;

  IF FOUND THEN
    RETURN jsonb_build_object('ok', true, 'token', v_token);
  END IF;

  -- Gera novo token
  v_token := encode(gen_random_bytes(12), 'hex');

  INSERT INTO links_convite (token, vaga_id, empresa_id, criado_por)
  VALUES (v_token, p_vaga_id, v_empresa_id, auth.uid())
  RETURNING id INTO v_link_id;

  RETURN jsonb_build_object('ok', true, 'token', v_token);
END;
$function$;

-- gravar_analise_curriculo(p_profissional_id uuid, p_nota numeric, p_selo text, p_analise_json jsonb)
CREATE OR REPLACE FUNCTION public.gravar_analise_curriculo(p_profissional_id uuid, p_nota numeric, p_selo text, p_analise_json jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  IF p_nota IS NULL OR p_nota < 0 OR p_nota > 5 THEN
    RAISE EXCEPTION 'Nota inválida (0-5).';
  END IF;

  PERFORM set_config('app.bypass_protecao', 'on', true);

  UPDATE public.profissionais
  SET nota_curriculo         = p_nota,
      selo_curriculo         = p_selo,  -- pode ser NULL (Caminho A)
      analise_curriculo_json = p_analise_json,
      analise_curriculo_em   = now()
  WHERE id = p_profissional_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Profissional não encontrado.';
  END IF;

  PERFORM set_config('app.bypass_protecao', 'off', true);

  RETURN jsonb_build_object('ok', true, 'profissional_id', p_profissional_id);
END;
$function$;

-- inserir_notificacao(p_usuario_id uuid, p_titulo text, p_mensagem text, p_icone text)
CREATE OR REPLACE FUNCTION public.inserir_notificacao(p_usuario_id uuid, p_titulo text, p_mensagem text, p_icone text DEFAULT '🔔'::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_id          uuid;
  v_tem_relacao int;
BEGIN
  -- Self-notification sempre permitido
  IF p_usuario_id = auth.uid() THEN
    INSERT INTO public.notificacoes (usuario_id, titulo, mensagem, icone)
    VALUES (p_usuario_id, p_titulo, p_mensagem, p_icone)
    RETURNING id INTO v_id;
    RETURN v_id;
  END IF;

  -- Admin pode notificar qualquer usuário
  IF public.is_admin() THEN
    INSERT INTO public.notificacoes (usuario_id, titulo, mensagem, icone)
    VALUES (p_usuario_id, p_titulo, p_mensagem, p_icone)
    RETURNING id INTO v_id;
    RETURN v_id;
  END IF;

  -- Sistema (chamadas internas SECURITY DEFINER de outras RPCs sem caller user) -- já são autenticadas por auth.uid()
  -- Caso auth.uid() seja NULL (chamada via cron/sistema), permite
  IF auth.uid() IS NULL THEN
    INSERT INTO public.notificacoes (usuario_id, titulo, mensagem, icone)
    VALUES (p_usuario_id, p_titulo, p_mensagem, p_icone)
    RETURNING id INTO v_id;
    RETURN v_id;
  END IF;

  -- Caso normal: caller e destinatário devem ter relação via contratacao
  SELECT COUNT(*) INTO v_tem_relacao
  FROM contratacoes c
  JOIN vagas v ON v.id = c.vaga_id
  JOIN empresas e ON e.id = v.empresa_id
  JOIN profissionais p ON p.id = c.profissional_id
  WHERE c.status IN ('confirmado', 'convite', 'cancelado')
    AND (
      (e.usuario_id = auth.uid() AND p.usuario_id = p_usuario_id)
      OR
      (p.usuario_id = auth.uid() AND e.usuario_id = p_usuario_id)
    );

  IF v_tem_relacao = 0 THEN
    RAISE EXCEPTION 'Sem relação ativa para enviar notificação';
  END IF;

  INSERT INTO public.notificacoes (usuario_id, titulo, mensagem, icone)
  VALUES (p_usuario_id, p_titulo, p_mensagem, p_icone)
  RETURNING id INTO v_id;

  RETURN v_id;
END;
$function$;

-- is_admin(p_user_id uuid)
CREATE OR REPLACE FUNCTION public.is_admin(p_user_id uuid DEFAULT auth.uid())
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT EXISTS (
    SELECT 1 FROM auth.users
    WHERE id = p_user_id
      AND email = ANY(ARRAY['escalei.adm@gmail.com'])
  );
$function$;

-- julgar_disputa(p_disputa_id uuid, p_aceitar boolean, p_parecer text)
CREATE OR REPLACE FUNCTION public.julgar_disputa(p_disputa_id uuid, p_aceitar boolean, p_parecer text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_user            uuid := auth.uid();
  v_email           text;
  v_admin_emails    text[] := ARRAY['escalei.adm@gmail.com'];
  v_disputa         RECORD;
  v_falta           RECORD;
  v_prof_user_id    uuid;
  v_prof_nome       text;
  v_empresa_user_id uuid;
  v_empresa_nome    text;
  v_vaga_titulo     text;
  v_revres          jsonb;
BEGIN
  IF v_user IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Sessão inválida');
  END IF;

  -- Valida admin via email
  SELECT email INTO v_email FROM auth.users WHERE id = v_user;
  IF NOT (v_email = ANY(v_admin_emails)) THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Sem permissão');
  END IF;

  -- Carrega disputa
  SELECT * INTO v_disputa FROM disputas_falta WHERE id = p_disputa_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Disputa não encontrada');
  END IF;
  IF v_disputa.status <> 'pendente' THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Disputa já foi julgada');
  END IF;

  -- Carrega falta e contexto
  SELECT f.*, v.titulo AS vaga_titulo, p.usuario_id AS prof_user_id, p.nome AS prof_nome
    INTO v_falta
    FROM faltas f
    JOIN vagas v ON v.id = f.vaga_id
    JOIN profissionais p ON p.id = f.profissional_id
   WHERE f.id = v_disputa.falta_id;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Falta original sumiu — disputa inválida');
  END IF;

  v_prof_user_id := v_falta.prof_user_id;
  v_prof_nome    := v_falta.prof_nome;
  v_vaga_titulo  := v_falta.vaga_titulo;

  -- Empresa que registrou a falta (via registrado_por_id se houver)
  SELECT e.usuario_id, e.nome
    INTO v_empresa_user_id, v_empresa_nome
    FROM empresas e
    JOIN vagas v ON v.empresa_id = e.id
   WHERE v.id = v_falta.vaga_id
   LIMIT 1;

  IF p_aceitar THEN
    -- Aceita disputa → revoga falta
    SELECT public.revogar_falta(v_falta.vaga_id, v_falta.profissional_id, 'disputa_aceita') INTO v_revres;

    UPDATE disputas_falta
       SET status        = 'aceita',
           resolvida_em  = now(),
           resolvida_por = v_user,
           parecer       = p_parecer
     WHERE id = p_disputa_id;

    -- Notifica prof
    PERFORM public.inserir_notificacao(
      v_prof_user_id,
      'Disputa aceita — falta removida',
      'Sua contestação da falta no evento "' || COALESCE(v_vaga_titulo,'sem título') ||
      '" foi aceita. A falta foi removida do seu histórico.' ||
      CASE WHEN p_parecer IS NOT NULL AND length(trim(p_parecer)) > 0
        THEN ' Parecer: ' || p_parecer ELSE '' END,
      '✅'
    );

    -- Notifica empresa
    IF v_empresa_user_id IS NOT NULL THEN
      PERFORM public.inserir_notificacao(
        v_empresa_user_id,
        'Falta revogada por disputa',
        'A falta que você registrou para ' || COALESCE(v_prof_nome,'o profissional') ||
        ' (vaga "' || COALESCE(v_vaga_titulo,'sem título') ||
        '") foi contestada e revogada pela administração.',
        'ℹ️'
      );
    END IF;

    RETURN jsonb_build_object('ok', true, 'acao', 'aceita', 'revogacao', v_revres);
  ELSE
    -- Rejeita disputa
    UPDATE disputas_falta
       SET status        = 'rejeitada',
           resolvida_em  = now(),
           resolvida_por = v_user,
           parecer       = p_parecer
     WHERE id = p_disputa_id;

    -- Notifica prof
    PERFORM public.inserir_notificacao(
      v_prof_user_id,
      'Disputa rejeitada',
      'Sua contestação da falta no evento "' || COALESCE(v_vaga_titulo,'sem título') ||
      '" foi rejeitada. A falta permanece no seu histórico.' ||
      CASE WHEN p_parecer IS NOT NULL AND length(trim(p_parecer)) > 0
        THEN ' Parecer: ' || p_parecer ELSE '' END,
      '🚫'
    );

    RETURN jsonb_build_object('ok', true, 'acao', 'rejeitada');
  END IF;
END;
$function$;

-- minhas_avaliacoes_feitas(p_tipo text)
CREATE OR REPLACE FUNCTION public.minhas_avaliacoes_feitas(p_tipo text)
 RETURNS TABLE(contratacao_id uuid)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  IF p_tipo NOT IN ('profissional', 'empresa') THEN
    RAISE EXCEPTION 'Tipo inválido: %', p_tipo;
  END IF;

  IF p_tipo = 'profissional' THEN
    RETURN QUERY
    SELECT a.contratacao_id
    FROM avaliacoes a
    JOIN contratacoes c ON c.id = a.contratacao_id
    WHERE a.avaliador_tipo = 'profissional'
      AND c.profissional_id IN (
        SELECT id FROM profissionais WHERE usuario_id = auth.uid()
      );
  ELSE
    RETURN QUERY
    SELECT a.contratacao_id
    FROM avaliacoes a
    JOIN contratacoes c ON c.id = a.contratacao_id
    WHERE a.avaliador_tipo = 'empresa'
      AND c.empresa_id IN (
        SELECT id FROM empresas WHERE usuario_id = auth.uid()
      );
  END IF;
END;
$function$;

-- notificar_vaga_compativel(p_vaga_id uuid)
CREATE OR REPLACE FUNCTION public.notificar_vaga_compativel(p_vaga_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_funcao       text;
  v_titulo       text;
  v_empresa_nome text;
  v_empresa_uid  uuid;
  v_notif_count  int := 0;
  r              RECORD;
BEGIN
  -- Busca dados da vaga e empresa
  SELECT v.funcao, v.titulo, e.nome, e.usuario_id
    INTO v_funcao, v_titulo, v_empresa_nome, v_empresa_uid
  FROM vagas v
  JOIN empresas e ON e.id = v.empresa_id
  WHERE v.id = p_vaga_id;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Vaga não encontrada');
  END IF;

  -- Notifica profissionais compatíveis
  FOR r IN
    SELECT p.usuario_id
    FROM profissionais p
    WHERE p.funcoes @> ARRAY[v_funcao]   -- tem a função no perfil
      AND p.aprovado = true
      AND (p.banido IS NULL OR p.banido = false)
      AND (p.bloqueado_ate IS NULL OR p.bloqueado_ate < now())
      AND p.usuario_id <> v_empresa_uid   -- não é a própria empresa
  LOOP
    INSERT INTO notificacoes (usuario_id, titulo, mensagem, icone)
    VALUES (
      r.usuario_id,
      'Nova vaga compatível',
      v_empresa_nome || ' publicou uma vaga de ' || v_funcao || ': "' || v_titulo || '"',
      '🔔'
    );
    v_notif_count := v_notif_count + 1;
  END LOOP;

  RETURN jsonb_build_object('ok', true, 'notificados', v_notif_count);
END;
$function$;

-- obter_token_checkin(p_evento_id uuid)
CREATE OR REPLACE FUNCTION public.obter_token_checkin(p_evento_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_empresa_usuario uuid;
  v_token           text;
  v_inicio          timestamptz;
  v_termino         timestamptz;
  v_nome            text;
BEGIN
  -- Confere ownership: só a empresa dona vê o token
  SELECT e.usuario_id, ev.nome
    INTO v_empresa_usuario, v_nome
  FROM eventos ev
  JOIN empresas e ON e.id = ev.empresa_id
  WHERE ev.id = p_evento_id;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Evento não encontrado');
  END IF;

  IF v_empresa_usuario <> auth.uid() THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Sem permissão');
  END IF;

  -- Janela do evento (min start → max end das vagas)
  SELECT MIN(data_evento), MAX(hora_termino)
    INTO v_inicio, v_termino
  FROM vagas WHERE evento_id = p_evento_id;

  IF v_inicio IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Evento sem funções publicadas');
  END IF;

  -- Pega o token existente; se não tem, gera e persiste
  SELECT checkin_token INTO v_token FROM eventos WHERE id = p_evento_id;
  IF v_token IS NULL OR length(v_token) < 16 THEN
    v_token := encode(extensions.gen_random_bytes(16), 'hex');
    UPDATE eventos SET checkin_token = v_token WHERE id = p_evento_id;
  END IF;

  RETURN jsonb_build_object(
    'ok', true,
    'token', v_token,
    'evento_id', p_evento_id,
    'nome', v_nome,
    'inicio', v_inicio,
    'termino', v_termino
  );
END;
$function$;

-- protege_campos_profissional()
CREATE OR REPLACE FUNCTION public.protege_campos_profissional()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  IF current_setting('app.bypass_protecao', true) = 'on' THEN
    RETURN NEW;
  END IF;
  IF auth.role() = 'authenticated' THEN
    NEW.nota_media            := OLD.nota_media;
    NEW.rank_geral            := OLD.rank_geral;
    NEW.eventos_total         := OLD.eventos_total;
    NEW.presenca_pct          := OLD.presenca_pct;
    NEW.faltas                := OLD.faltas;
    NEW.banido                := OLD.banido;
    NEW.bloqueado_ate         := OLD.bloqueado_ate;
    NEW.aprovado              := OLD.aprovado;
    NEW.cpf                   := OLD.cpf;
    NEW.referencia_verificada := OLD.referencia_verificada;
    NEW.nota_curriculo        := OLD.nota_curriculo;
    NEW.selo_curriculo        := OLD.selo_curriculo;
    NEW.analise_curriculo_json:= OLD.analise_curriculo_json;
    NEW.analise_curriculo_em  := OLD.analise_curriculo_em;
    NEW.reprovado_em          := OLD.reprovado_em;
  END IF;
  RETURN NEW;
END;
$function$;

-- reabrir_vaga_apos_desistencia()
CREATE OR REPLACE FUNCTION public.reabrir_vaga_apos_desistencia()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  confirmados_count INTEGER;
  total_spots INTEGER;
BEGIN
  -- Só executa quando status muda de 'confirmado' para 'desistiu'
  IF OLD.status = 'confirmado' AND NEW.status = 'desistiu' THEN
    -- Conta quantos ainda estão confirmados nessa vaga (acesso total, sem RLS)
    SELECT COUNT(*) INTO confirmados_count
    FROM public.contratacoes
    WHERE vaga_id = NEW.vaga_id AND status = 'confirmado';

    -- Busca total de vagas disponíveis
    SELECT total_vagas INTO total_spots
    FROM public.vagas
    WHERE id = NEW.vaga_id;

    -- Se sobrou vaga, reabre
    IF confirmados_count < total_spots THEN
      UPDATE public.vagas SET status = 'ativa' WHERE id = NEW.vaga_id;
    END IF;
  END IF;

  RETURN NEW;
END;
$function$;

-- recalcular_nota_media()
CREATE OR REPLACE FUNCTION public.recalcular_nota_media()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_count_tipos   int;
  v_media         numeric;
  v_outro_id      uuid;
  v_outro_tipo    text;
BEGIN
  SELECT count(DISTINCT avaliador_tipo)
  INTO v_count_tipos
  FROM avaliacoes
  WHERE contratacao_id = NEW.contratacao_id;

  IF v_count_tipos < 2 AND NEW.created_at >= (now() - interval '72 hours') THEN
    RETURN NEW;
  END IF;

  -- selo: permite que este recalculo legitimo escreva nos campos protegidos
  PERFORM set_config('app.bypass_protecao', 'on', true);

  SELECT ROUND(AVG(nota)::numeric, 2) INTO v_media
  FROM avaliacoes_visiveis
  WHERE avaliado_id = NEW.avaliado_id;

  IF NEW.avaliador_tipo = 'empresa' THEN
    UPDATE profissionais SET nota_media = COALESCE(v_media, 0) WHERE id = NEW.avaliado_id;
  ELSE
    UPDATE empresas SET nota_media = COALESCE(v_media, 0) WHERE id = NEW.avaliado_id;
  END IF;

  IF v_count_tipos >= 2 THEN
    SELECT avaliado_id, avaliador_tipo
    INTO v_outro_id, v_outro_tipo
    FROM avaliacoes
    WHERE contratacao_id = NEW.contratacao_id
      AND id <> NEW.id
    LIMIT 1;

    IF v_outro_id IS NOT NULL THEN
      SELECT ROUND(AVG(nota)::numeric, 2) INTO v_media
      FROM avaliacoes_visiveis
      WHERE avaliado_id = v_outro_id;

      IF v_outro_tipo = 'empresa' THEN
        UPDATE profissionais SET nota_media = COALESCE(v_media, 0) WHERE id = v_outro_id;
      ELSE
        UPDATE empresas SET nota_media = COALESCE(v_media, 0) WHERE id = v_outro_id;
      END IF;
    END IF;
  END IF;

  PERFORM set_config('app.bypass_protecao', 'off', true);

  RETURN NEW;
END;
$function$;

-- registrar_checkin(p_evento_id uuid, p_token text, p_lat numeric, p_lng numeric)
CREATE OR REPLACE FUNCTION public.registrar_checkin(p_evento_id uuid, p_token text, p_lat numeric DEFAULT NULL::numeric, p_lng numeric DEFAULT NULL::numeric)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_user        uuid := auth.uid();
  v_prof_id     uuid;
  v_prof_nome   text;
  v_token_real  text;
  v_inicio      timestamptz;
  v_termino     timestamptz;
  v_agora       timestamptz := now();
  v_janela_ini  timestamptz;
  v_janela_fim  timestamptz;
  v_conts       int;
  v_acao        text;
  v_already_out int;
BEGIN
  IF v_user IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Sessão inválida');
  END IF;

  SELECT id, nome INTO v_prof_id, v_prof_nome
    FROM profissionais WHERE usuario_id = v_user;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Apenas profissionais fazem check-in');
  END IF;

  SELECT checkin_token INTO v_token_real
    FROM eventos WHERE id = p_evento_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Evento não encontrado');
  END IF;
  IF v_token_real IS NULL OR v_token_real <> p_token THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'QR code inválido ou expirado');
  END IF;

  SELECT MIN(data_evento), MAX(hora_termino)
    INTO v_inicio, v_termino
  FROM vagas WHERE evento_id = p_evento_id;

  IF v_inicio IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Evento sem funções');
  END IF;

  v_janela_ini := v_inicio - interval '1 hour';
  v_janela_fim := v_termino;

  IF v_agora < v_janela_ini THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Check-in só libera 1h antes do início');
  END IF;

  IF v_agora > v_janela_fim THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Janela de check-in encerrada (evento terminou)');
  END IF;

  SELECT COUNT(*) INTO v_conts
    FROM contratacoes c
    JOIN vagas v ON v.id = c.vaga_id
   WHERE v.evento_id = p_evento_id
     AND c.profissional_id = v_prof_id
     AND c.status = 'confirmado';

  IF v_conts = 0 THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Você não tem contratação confirmada neste evento');
  END IF;

  -- Decide check-in vs check-out
  SELECT COUNT(*) INTO v_already_out
    FROM contratacoes c
    JOIN vagas v ON v.id = c.vaga_id
   WHERE v.evento_id = p_evento_id
     AND c.profissional_id = v_prof_id
     AND c.status = 'confirmado'
     AND c.checkin_em IS NULL;

  IF v_already_out > 0 THEN
    -- Primeiro scan: check-in (qualquer hora dentro da janela, inclusive 1h antes)
    UPDATE contratacoes c
       SET checkin_em  = v_agora,
           checkin_lat = p_lat,
           checkin_lng = p_lng,
           presenca    = 'presente',
           compareceu  = true
      FROM vagas v
     WHERE v.id = c.vaga_id
       AND v.evento_id = p_evento_id
       AND c.profissional_id = v_prof_id
       AND c.status = 'confirmado'
       AND c.checkin_em IS NULL;
    v_acao := 'checkin';
  ELSE
    -- Segundo scan: check-out
    SELECT COUNT(*) INTO v_already_out
      FROM contratacoes c
      JOIN vagas v ON v.id = c.vaga_id
     WHERE v.evento_id = p_evento_id
       AND c.profissional_id = v_prof_id
       AND c.status = 'confirmado'
       AND c.checkout_em IS NULL;

    IF v_already_out = 0 THEN
      RETURN jsonb_build_object('ok', false, 'erro', 'Você já fez check-in e check-out neste evento');
    END IF;

    -- NOVA REGRA: check-out só libera DEPOIS do início do evento
    IF v_agora < v_inicio THEN
      RETURN jsonb_build_object(
        'ok', false,
        'erro', 'Check-out só libera após o início do evento (às ' ||
                to_char(v_inicio AT TIME ZONE 'America/Sao_Paulo', 'HH24:MI') || ')'
      );
    END IF;

    UPDATE contratacoes c
       SET checkout_em  = v_agora,
           checkout_lat = p_lat,
           checkout_lng = p_lng
      FROM vagas v
     WHERE v.id = c.vaga_id
       AND v.evento_id = p_evento_id
       AND c.profissional_id = v_prof_id
       AND c.status = 'confirmado'
       AND c.checkout_em IS NULL;
    v_acao := 'checkout';
  END IF;

  RETURN jsonb_build_object(
    'ok', true,
    'acao', v_acao,
    'em', v_agora,
    'profissional', v_prof_nome
  );
END;
$function$;

-- registrar_falta(p_vaga_id uuid, p_profissional_id uuid)
CREATE OR REPLACE FUNCTION public.registrar_falta(p_vaga_id uuid, p_profissional_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_empresa_usuario_id uuid;
  v_empresa_nome       text;
BEGIN
  SELECT e.usuario_id, e.nome INTO v_empresa_usuario_id, v_empresa_nome
  FROM vagas v JOIN empresas e ON e.id = v.empresa_id
  WHERE v.id = p_vaga_id;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Vaga não encontrada');
  END IF;

  IF v_empresa_usuario_id <> auth.uid() THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Sem permissão para esta vaga');
  END IF;

  -- Só marca falta de quem estava confirmado nesta vaga
  IF NOT EXISTS (
    SELECT 1 FROM contratacoes
    WHERE vaga_id = p_vaga_id AND profissional_id = p_profissional_id AND status = 'confirmado'
  ) THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Contratação confirmada não encontrada');
  END IF;

  RETURN public._aplicar_falta(p_vaga_id, p_profissional_id, v_empresa_nome, auth.uid());
END;
$function$;

-- registrar_presenca(p_vaga_id uuid, p_profissional_id uuid, p_compareceu boolean, p_lat numeric, p_lng numeric)
CREATE OR REPLACE FUNCTION public.registrar_presenca(p_vaga_id uuid, p_profissional_id uuid, p_compareceu boolean, p_lat numeric DEFAULT NULL::numeric, p_lng numeric DEFAULT NULL::numeric)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_empresa_user_id uuid;
  v_resultado       jsonb;
BEGIN
  -- Verifica que o caller é dono da vaga
  SELECT e.usuario_id INTO v_empresa_user_id
  FROM vagas v
  JOIN empresas e ON e.id = v.empresa_id
  WHERE v.id = p_vaga_id;

  IF NOT FOUND OR v_empresa_user_id <> auth.uid() THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Sem permissão para esta vaga');
  END IF;

  -- Atualiza compareceu na contratação
  UPDATE contratacoes
  SET compareceu = p_compareceu
  WHERE vaga_id = p_vaga_id AND profissional_id = p_profissional_id;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Contratação não encontrada');
  END IF;

  -- Se não compareceu → registra falta (reutiliza lógica existente)
  IF NOT p_compareceu THEN
    SELECT public.registrar_falta(p_vaga_id, p_profissional_id) INTO v_resultado;
    RETURN v_resultado || jsonb_build_object('presenca_registrada', true);
  END IF;

  RETURN jsonb_build_object('ok', true, 'compareceu', true, 'presenca_registrada', true);
END;
$function$;

-- registrar_presenca_estado(p_vaga_id uuid, p_profissional_id uuid, p_estado text, p_lat numeric, p_lng numeric)
CREATE OR REPLACE FUNCTION public.registrar_presenca_estado(p_vaga_id uuid, p_profissional_id uuid, p_estado text, p_lat numeric DEFAULT NULL::numeric, p_lng numeric DEFAULT NULL::numeric)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_owner       uuid;
  v_anterior    text;
  v_compareceu  boolean;
  v_res         jsonb;
  v_rev_res     jsonb;
BEGIN
  IF p_estado NOT IN ('presente','saiu_autorizado','saiu_desleixo','faltou') THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Estado inválido');
  END IF;

  SELECT e.usuario_id INTO v_owner
    FROM vagas v JOIN empresas e ON e.id = v.empresa_id
   WHERE v.id = p_vaga_id;

  IF NOT FOUND OR v_owner <> auth.uid() THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Sem permissão');
  END IF;

  SELECT presenca INTO v_anterior
    FROM contratacoes
   WHERE vaga_id = p_vaga_id AND profissional_id = p_profissional_id;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Contratação não encontrada');
  END IF;

  v_compareceu := (p_estado IN ('presente','saiu_autorizado'));

  UPDATE contratacoes
     SET presenca   = p_estado,
         compareceu = v_compareceu
   WHERE vaga_id = p_vaga_id AND profissional_id = p_profissional_id;

  -- Entra em estado punitivo: aplica falta
  IF p_estado IN ('saiu_desleixo','faltou')
     AND (v_anterior IS NULL OR v_anterior NOT IN ('saiu_desleixo','faltou')) THEN
    SELECT public.registrar_falta(p_vaga_id, p_profissional_id) INTO v_res;
    RETURN COALESCE(v_res,'{}'::jsonb) ||
           jsonb_build_object('ok', true, 'presenca', p_estado, 'compareceu', v_compareceu);
  END IF;

  -- Sai de estado punitivo: revoga falta
  IF p_estado NOT IN ('saiu_desleixo','faltou')
     AND v_anterior IN ('saiu_desleixo','faltou') THEN
    SELECT public.revogar_falta(p_vaga_id, p_profissional_id, 'reclassificacao_presenca') INTO v_rev_res;
    RETURN COALESCE(v_rev_res,'{}'::jsonb) ||
           jsonb_build_object('ok', true, 'presenca', p_estado, 'compareceu', v_compareceu, 'falta_revogada', true);
  END IF;

  RETURN jsonb_build_object('ok', true, 'presenca', p_estado, 'compareceu', v_compareceu);
END;
$function$;

-- reprovar_profissional(p_prof_id uuid, p_motivo text)
CREATE OR REPLACE FUNCTION public.reprovar_profissional(p_prof_id uuid, p_motivo text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_email text;
  v_atual jsonb;
  v_novo jsonb;
BEGIN
  SELECT email INTO v_email FROM auth.users WHERE id = auth.uid();
  IF v_email IS NULL OR v_email != 'escalei.adm@gmail.com' THEN
    RAISE EXCEPTION 'Acesso restrito ao admin.';
  END IF;

  SELECT analise_curriculo_json INTO v_atual FROM public.profissionais WHERE id = p_prof_id;
  v_novo := COALESCE(v_atual, '{}'::jsonb)
    || jsonb_build_object('motivo_reprovacao', COALESCE(p_motivo, ''));

  PERFORM set_config('app.bypass_protecao', 'on', true);
  UPDATE public.profissionais
    SET aprovado = false,
        reprovado_em = now(),
        analise_curriculo_json = v_novo
    WHERE id = p_prof_id;
  PERFORM set_config('app.bypass_protecao', 'off', true);

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Profissional não encontrado.';
  END IF;

  RETURN jsonb_build_object('ok', true);
END;
$function$;

-- resolver_token_convite(p_token text)
CREATE OR REPLACE FUNCTION public.resolver_token_convite(p_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_link   public.links_convite%ROWTYPE;
  v_vaga   RECORD;
BEGIN
  SELECT * INTO v_link
  FROM links_convite
  WHERE token = p_token AND ativo = true;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Link inválido ou expirado');
  END IF;

  IF v_link.usos >= v_link.max_usos THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'Este link atingiu o limite de usos');
  END IF;

  -- Incrementa uso
  UPDATE links_convite SET usos = usos + 1 WHERE id = v_link.id;

  -- Retorna dados da vaga
  SELECT v.id, v.titulo, v.funcao, v.valor, v.data_evento,
         v.hora_termino, v.local, v.status, e.nome as empresa_nome
    INTO v_vaga
  FROM vagas v
  JOIN empresas e ON e.id = v.empresa_id
  WHERE v.id = v_link.vaga_id;

  RETURN jsonb_build_object(
    'ok', true,
    'vaga_id', v_link.vaga_id,
    'titulo', v_vaga.titulo,
    'funcao', v_vaga.funcao,
    'valor', v_vaga.valor,
    'data_evento', v_vaga.data_evento,
    'hora_termino', v_vaga.hora_termino,
    'local', v_vaga.local,
    'status', v_vaga.status,
    'empresa_nome', v_vaga.empresa_nome
  );
END;
$function$;

-- revogar_falta(p_vaga_id uuid, p_profissional_id uuid, p_motivo text)
CREATE OR REPLACE FUNCTION public.revogar_falta(p_vaga_id uuid, p_profissional_id uuid, p_motivo text DEFAULT 'reclassificacao'::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_valid_count   int;
  v_latest_at     timestamptz;
  v_dias          int;
  v_novo_bloq     timestamptz;
BEGIN
  PERFORM set_config('app.bypass_protecao', 'on', true);

  -- Marca a falta como revogada (soft delete)
  UPDATE faltas
     SET revogada_em  = now(),
         revogada_por = auth.uid(),
         motivo       = p_motivo
   WHERE vaga_id = p_vaga_id
     AND profissional_id = p_profissional_id
     AND revogada_em IS NULL;

  IF NOT FOUND THEN
    PERFORM set_config('app.bypass_protecao', 'off', true);
    RETURN jsonb_build_object('ok', false, 'erro', 'Falta não encontrada ou já revogada');
  END IF;

  -- Conta faltas válidas (não revogadas) em 90d
  SELECT COUNT(*), MAX(created_at)
    INTO v_valid_count, v_latest_at
  FROM faltas
  WHERE profissional_id = p_profissional_id
    AND revogada_em IS NULL
    AND created_at > now() - interval '90 days';

  -- Recalcula bloqueio/banimento
  IF v_valid_count = 0 THEN
    UPDATE profissionais
       SET bloqueado_ate = NULL, banido = false
     WHERE id = p_profissional_id;
  ELSIF v_valid_count >= 4 THEN
    UPDATE profissionais
       SET banido = true, bloqueado_ate = NULL
     WHERE id = p_profissional_id;
  ELSE
    v_dias := CASE v_valid_count WHEN 1 THEN 7 WHEN 2 THEN 21 WHEN 3 THEN 30 END;
    v_novo_bloq := v_latest_at + (v_dias || ' days')::interval;
    IF v_novo_bloq > now() THEN
      UPDATE profissionais
         SET bloqueado_ate = v_novo_bloq, banido = false
       WHERE id = p_profissional_id;
    ELSE
      UPDATE profissionais
         SET bloqueado_ate = NULL, banido = false
       WHERE id = p_profissional_id;
    END IF;
  END IF;

  PERFORM set_config('app.bypass_protecao', 'off', true);

  RETURN jsonb_build_object(
    'ok', true,
    'total_faltas_validas', v_valid_count,
    'novo_bloqueado_ate', (SELECT bloqueado_ate FROM profissionais WHERE id = p_profissional_id),
    'banido', (SELECT banido FROM profissionais WHERE id = p_profissional_id)
  );
END;
$function$;

-- salvar_cpf(p_cpf text)
CREATE OR REPLACE FUNCTION public.salvar_cpf(p_cpf text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_cpf_norm text;
  v_existe   int;
  v_prof_id  uuid;
BEGIN
  v_cpf_norm := regexp_replace(p_cpf, '[^0-9]', '', 'g');

  IF length(v_cpf_norm) <> 11 THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'CPF inválido');
  END IF;

  -- Verifica unicidade
  SELECT COUNT(*) INTO v_existe
  FROM profissionais
  WHERE cpf = v_cpf_norm
    AND usuario_id <> auth.uid();

  IF v_existe > 0 THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'CPF já cadastrado por outro usuário');
  END IF;

  -- Salva no próprio perfil
  UPDATE profissionais SET cpf = v_cpf_norm WHERE usuario_id = auth.uid()
  RETURNING id INTO v_prof_id;

  RETURN jsonb_build_object('ok', true, 'prof_id', v_prof_id);
END;
$function$;

-- sincronizar_campos_profissional()
CREATE OR REPLACE FUNCTION public.sincronizar_campos_profissional()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  -- Atualiza meses_ativo de todos os profissionais
  UPDATE profissionais
  SET meses_ativo = EXTRACT(MONTH FROM age(now(), created_at))
                  + EXTRACT(YEAR FROM age(now(), created_at)) * 12;

  -- Marca os primeiros 50 cadastros como pioneiros
  UPDATE profissionais p
  SET pioneiro = true
  WHERE p.id IN (
    SELECT id FROM profissionais
    ORDER BY created_at ASC
    LIMIT 50
  );
END;
$function$;

-- trg_atualizar_eventos_total()
CREATE OR REPLACE FUNCTION public.trg_atualizar_eventos_total()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  IF NEW.status = 'confirmado' THEN
    PERFORM set_config('app.bypass_protecao', 'on', true);
    UPDATE profissionais
    SET eventos_total = (
      SELECT COUNT(*) FROM contratacoes
      WHERE profissional_id = NEW.profissional_id AND status = 'confirmado'
    )
    WHERE id = NEW.profissional_id;
    PERFORM set_config('app.bypass_protecao', 'off', true);
  END IF;
  RETURN NEW;
END;
$function$;

-- trg_atualizar_meses_ativo()
CREATE OR REPLACE FUNCTION public.trg_atualizar_meses_ativo()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  NEW.meses_ativo := EXTRACT(MONTH FROM age(now(), NEW.created_at))
                   + EXTRACT(YEAR FROM age(now(), NEW.created_at)) * 12;
  RETURN NEW;
END;
$function$;

-- verificar_cpf(p_cpf text)
CREATE OR REPLACE FUNCTION public.verificar_cpf(p_cpf text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_existe int;
BEGIN
  -- Normaliza: só dígitos
  p_cpf := regexp_replace(p_cpf, '[^0-9]', '', 'g');

  IF length(p_cpf) <> 11 THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'CPF inválido');
  END IF;

  SELECT COUNT(*) INTO v_existe FROM profissionais WHERE cpf = p_cpf;

  IF v_existe > 0 THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'CPF já cadastrado na plataforma');
  END IF;

  RETURN jsonb_build_object('ok', true);
END;
$function$;
