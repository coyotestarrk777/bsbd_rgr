--
-- PostgreSQL database dump
--

\restrict csXf1WpPbCxBAfKZubxjBmaQb9ITLyoDt58f5dnFPWGT0r3vYFH1xAeHbO1WcnT

-- Dumped from database version 16.15 (Debian 16.15-1.pgdg13+2)
-- Dumped by pg_dump version 16.15 (Debian 16.15-1.pgdg13+2)

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: app; Type: SCHEMA; Schema: -; Owner: ddl_admin
--

CREATE SCHEMA app;


ALTER SCHEMA app OWNER TO ddl_admin;

--
-- Name: audit; Type: SCHEMA; Schema: -; Owner: security_admin
--

CREATE SCHEMA audit;


ALTER SCHEMA audit OWNER TO security_admin;

--
-- Name: ref; Type: SCHEMA; Schema: -; Owner: ddl_admin
--

CREATE SCHEMA ref;


ALTER SCHEMA ref OWNER TO ddl_admin;

--
-- Name: stg; Type: SCHEMA; Schema: -; Owner: ddl_admin
--

CREATE SCHEMA stg;


ALTER SCHEMA stg OWNER TO ddl_admin;

--
-- Name: pgaudit; Type: EXTENSION; Schema: -; Owner: -
--

CREATE EXTENSION IF NOT EXISTS pgaudit WITH SCHEMA public;


--
-- Name: EXTENSION pgaudit; Type: COMMENT; Schema: -; Owner: 
--

COMMENT ON EXTENSION pgaudit IS 'provides auditing functionality';


--
-- Name: pgcrypto; Type: EXTENSION; Schema: -; Owner: -
--

CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA public;


--
-- Name: EXTENSION pgcrypto; Type: COMMENT; Schema: -; Owner: 
--

COMMENT ON EXTENSION pgcrypto IS 'cryptographic functions';


--
-- Name: approve_formula(integer); Type: FUNCTION; Schema: app; Owner: dml_admin
--

CREATE FUNCTION app.approve_formula(p_formula_id integer) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'app', 'audit', 'pg_temp'
    AS $$
DECLARE
  v_params jsonb := jsonb_build_object('formula_id', p_formula_id);  -- [ЗАДАНИЕ 4]
  v_status varchar;
  v_sum    numeric;
BEGIN
  SELECT status INTO v_status FROM app.formula
   WHERE formula_id = p_formula_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Рецептура % не найдена', p_formula_id;
  END IF;
  IF v_status <> 'draft' THEN
    RAISE EXCEPTION 'Утвердить можно только draft, сейчас: %', v_status;
  END IF;
  SELECT COALESCE(sum(percent), 0) INTO v_sum
    FROM app.formula_item WHERE formula_id = p_formula_id;
  IF v_sum <> 100 THEN
    RAISE EXCEPTION 'Сумма долей = %, должна быть 100', v_sum;
  END IF;

  UPDATE app.formula SET status = 'approved' WHERE formula_id = p_formula_id;
  PERFORM audit.log_function_call('app.approve_formula', v_params, true);   -- [ЗАДАНИЕ 4]
EXCEPTION WHEN OTHERS THEN                                                  -- [ЗАДАНИЕ 4]
  PERFORM audit.log_function_call('app.approve_formula', v_params, false, SQLERRM);
  RAISE WARNING 'approve_formula: %', SQLERRM;
END $$;


ALTER FUNCTION app.approve_formula(p_formula_id integer) OWNER TO dml_admin;

--
-- Name: ctx_segment(); Type: FUNCTION; Schema: app; Owner: security_admin
--

CREATE FUNCTION app.ctx_segment() RETURNS smallint
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'ref', 'pg_temp'
    AS $$
  SELECT rs.segment_id
  FROM ref.role_segment rs
  WHERE rs.role_name = session_user
    AND rs.segment_id = NULLIF(current_setting('app.segment_id', true), '')::smallint
$$;


ALTER FUNCTION app.ctx_segment() OWNER TO security_admin;

--
-- Name: log_session_start(); Type: FUNCTION; Schema: app; Owner: security_admin
--

CREATE FUNCTION app.log_session_start() RETURNS void
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
    INSERT INTO audit.login_log (login_time, username, client_ip)
    SELECT backend_start, session_user, client_addr
    FROM pg_catalog.pg_stat_activity
    WHERE pid = pg_catalog.pg_backend_pid()
    ON CONFLICT (username, login_time) DO NOTHING;
$$;


ALTER FUNCTION app.log_session_start() OWNER TO security_admin;

--
-- Name: register_batch(integer, numeric, integer); Type: FUNCTION; Schema: app; Owner: dml_admin
--

CREATE FUNCTION app.register_batch(p_formula_id integer, p_qty_kg numeric, p_supervisor_id integer) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'app', 'audit', 'pg_temp'
    AS $$
DECLARE
  v_params jsonb := jsonb_build_object('formula_id', p_formula_id,
                                       'qty_kg', p_qty_kg,
                                       'supervisor_id', p_supervisor_id);
  v_status varchar;
  v_seg    smallint;
  v_id     int;
BEGIN
  v_seg := app.ctx_segment();
  IF v_seg IS NULL THEN
    RAISE EXCEPTION 'Контекст сегмента не установлен (вызовите app.set_session_ctx)';
  END IF;

  IF p_qty_kg IS NULL OR p_qty_kg <= 0 THEN
    RAISE EXCEPTION 'Объём партии должен быть больше 0, получено: %', p_qty_kg;
  END IF;

  SELECT status INTO v_status FROM app.formula WHERE formula_id = p_formula_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Рецептура % не найдена в сегменте %', p_formula_id, v_seg;
  ELSIF v_status <> 'approved' THEN
    RAISE EXCEPTION 'Рецептура % в статусе %, нужна approved', p_formula_id, v_status;
  END IF;

  IF NOT EXISTS (SELECT 1 FROM app.employee WHERE employee_id = p_supervisor_id) THEN
    RAISE EXCEPTION 'Сотрудник % не найден в сегменте %', p_supervisor_id, v_seg;
  END IF;

  INSERT INTO app.production_batch
         (formula_id, batch_code, produced_at, qty_kg, supervisor_id, segment_id)
  VALUES (p_formula_id,
          'B-' || to_char(now(), 'YYYYMMDD') || '-' || substr(gen_random_uuid()::text, 1, 6),
          current_date, p_qty_kg, p_supervisor_id, v_seg)
  RETURNING batch_id INTO v_id;

  PERFORM audit.log_function_call('app.register_batch', v_params, true);
  RETURN v_id;
EXCEPTION WHEN OTHERS THEN
  PERFORM audit.log_function_call('app.register_batch', v_params, false, SQLERRM);
  RAISE WARNING 'register_batch: %', SQLERRM;
  RETURN NULL;
END
$$;


ALTER FUNCTION app.register_batch(p_formula_id integer, p_qty_kg numeric, p_supervisor_id integer) OWNER TO dml_admin;

--
-- Name: request_temp_privilege(text, integer); Type: FUNCTION; Schema: app; Owner: security_admin
--

CREATE FUNCTION app.request_temp_privilege(operation_name text, duration_min integer) RETURNS timestamp with time zone
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'audit', 'pg_temp'
    AS $$
DECLARE
  v_op      text := operation_name;
  v_dur     int  := duration_min;
  v_caller  name := session_user;
  v_max     int;
  v_expires timestamptz;
  v_reason  text;
BEGIN
  SELECT max(p.max_minutes) INTO v_max
    FROM audit.temp_privilege_policy p
   WHERE p.operation = v_op
     AND pg_has_role(v_caller, p.role_name, 'member');

  IF v_max IS NULL THEN
    v_reason := 'операция не разрешена для роли';
  ELSIF v_dur IS NULL OR v_dur < 1 THEN
    v_reason := 'длительность должна быть не меньше 1 минуты';
  ELSIF v_dur > v_max THEN
    v_reason := format('длительность %s мин превышает лимит %s мин', v_dur, v_max);
  END IF;

  IF v_reason IS NOT NULL THEN
    INSERT INTO audit.temp_access_log (caller_role, operation, requested_minutes, granted, deny_reason)
    VALUES (v_caller, coalesce(v_op, '<null>'), v_dur, false, v_reason);
    RAISE WARNING 'request_temp_privilege: отказ (%): %', v_op, v_reason;
    RETURN NULL;
  END IF;

  v_expires := clock_timestamp() + make_interval(mins => v_dur);
  INSERT INTO audit.temp_access_log (caller_role, operation, requested_minutes, expires_at, granted)
  VALUES (v_caller, v_op, v_dur, v_expires, true);
  RETURN v_expires;
END
$$;


ALTER FUNCTION app.request_temp_privilege(operation_name text, duration_min integer) OWNER TO security_admin;

--
-- Name: set_salary(integer, numeric); Type: FUNCTION; Schema: app; Owner: dml_admin
--

CREATE FUNCTION app.set_salary(p_employee_id integer, p_new_salary numeric) RETURNS numeric
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'app', 'audit', 'pg_temp'
    AS $$
DECLARE
  v_params jsonb := jsonb_build_object('employee_id', p_employee_id); -- [ЗАДАНИЕ 4] без суммы!
  v_old numeric;
BEGIN
  IF p_new_salary IS NULL OR p_new_salary < 0 THEN
    RAISE EXCEPTION 'Оклад должен быть неотрицательным';
  END IF;
  SELECT salary INTO v_old FROM app.employee
   WHERE employee_id = p_employee_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Сотрудник % не найден', p_employee_id;
  END IF;
  IF v_old > 0 AND p_new_salary > v_old * 1.3 THEN
    RAISE EXCEPTION 'Повышение более чем на 30%% запрещено';
  END IF;

  UPDATE app.employee SET salary = p_new_salary WHERE employee_id = p_employee_id;
  PERFORM audit.log_function_call('app.set_salary', v_params, true);   -- [ЗАДАНИЕ 4]
  RETURN p_new_salary;
EXCEPTION WHEN OTHERS THEN                                             -- [ЗАДАНИЕ 4]
  PERFORM audit.log_function_call('app.set_salary', v_params, false, SQLERRM);
  RAISE WARNING 'set_salary: %', SQLERRM;
  RETURN NULL;
END $$;


ALTER FUNCTION app.set_salary(p_employee_id integer, p_new_salary numeric) OWNER TO dml_admin;

--
-- Name: set_session_ctx(integer, integer); Type: FUNCTION; Schema: app; Owner: security_admin
--

CREATE FUNCTION app.set_session_ctx(p_segment_id integer, p_actor_id integer DEFAULT NULL::integer) RETURNS smallint
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'ref', 'pg_temp'
    AS $$
BEGIN
  IF p_segment_id IS NULL THEN
    RAISE EXCEPTION 'set_session_ctx: segment_id не задан'
      USING ERRCODE = '22004';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM ref.segment WHERE segment_id = p_segment_id) THEN
    RAISE EXCEPTION 'set_session_ctx: сегмент % не существует', p_segment_id
      USING ERRCODE = '22023';
  END IF;

  IF NOT EXISTS (
        SELECT 1 FROM ref.role_segment
         WHERE role_name  = session_user
           AND segment_id = p_segment_id) THEN
    RAISE EXCEPTION 'set_session_ctx: роль % не имеет доступа к сегменту %',
      session_user, p_segment_id
      USING ERRCODE = '42501';
  END IF;

  PERFORM set_config('app.segment_id', p_segment_id::text, true);          -- SET LOCAL
  PERFORM set_config('app.actor_id',   COALESCE(p_actor_id::text, ''), true);

  RETURN p_segment_id::smallint;
END
$$;


ALTER FUNCTION app.set_session_ctx(p_segment_id integer, p_actor_id integer) OWNER TO security_admin;

--
-- Name: set_supplier_bank(integer, text); Type: FUNCTION; Schema: app; Owner: postgres
--

CREATE FUNCTION app.set_supplier_bank(p_supplier_id integer, p_iban text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'app', 'public', 'pg_temp'
    AS $$
BEGIN
    UPDATE app.supplier
       SET bank_details = pgp_sym_encrypt(p_iban, current_setting('app.enc_key'), 'cipher-algo=aes256')
     WHERE supplier_id = p_supplier_id;
END;
$$;


ALTER FUNCTION app.set_supplier_bank(p_supplier_id integer, p_iban text) OWNER TO postgres;

--
-- Name: FUNCTION set_supplier_bank(p_supplier_id integer, p_iban text); Type: COMMENT; Schema: app; Owner: postgres
--

COMMENT ON FUNCTION app.set_supplier_bank(p_supplier_id integer, p_iban text) IS 'Шифрование банковских реквизитов поставщика (pgcrypto, AES-256). Ключ берётся из app.enc_key';


--
-- Name: backup_audit_logs(integer); Type: FUNCTION; Schema: audit; Owner: security_admin
--

CREATE FUNCTION audit.backup_audit_logs(days_interval integer) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
DECLARE
  v_cutoff timestamptz;
  v_moved  int;
BEGIN
  IF days_interval IS NULL OR days_interval < 0 THEN
    RAISE EXCEPTION 'backup_audit_logs: days_interval должен быть неотрицательным числом, получено: %',
      days_interval;
  END IF;

  v_cutoff := now() - make_interval(days => days_interval);

  WITH moved AS (
    DELETE FROM audit.row_change_log
     WHERE changed_at < v_cutoff
    RETURNING change_id, changed_at, db_user, effective_role, actor_id, segment_id,
              table_name, operation, row_pk, row_old, row_new, changed_cols, txid
  )
  INSERT INTO audit.row_change_log_archive
         (change_id, changed_at, db_user, effective_role, actor_id, segment_id,
          table_name, operation, row_pk, row_old, row_new, changed_cols, txid)
  SELECT change_id, changed_at, db_user, effective_role, actor_id, segment_id,
         table_name, operation, row_pk, row_old, row_new, changed_cols, txid
    FROM moved;
  GET DIAGNOSTICS v_moved = ROW_COUNT;

  -- сам перенос тоже оставляет след в основном журнале
  INSERT INTO audit.row_change_log (db_user, effective_role, table_name, operation, row_new)
  VALUES (session_user, current_setting('role', true), 'audit.row_change_log', 'ARCHIVE',
          jsonb_build_object('moved', v_moved,
                             'older_than_days', days_interval,
                             'cutoff', v_cutoff));
  RETURN v_moved;
END
$$;


ALTER FUNCTION audit.backup_audit_logs(days_interval integer) OWNER TO security_admin;

--
-- Name: enforce_temp_privilege(); Type: FUNCTION; Schema: audit; Owner: security_admin
--

CREATE FUNCTION audit.enforce_temp_privilege() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'audit', 'pg_temp'
    AS $$
DECLARE
  v_op   text := TG_ARGV[0];
  v_role text := TG_ARGV[1];
BEGIN
  IF pg_has_role(session_user, v_role::name, 'member')
     AND NOT audit.has_temp_privilege(v_op) THEN
    RAISE EXCEPTION
      'Операция "%" требует временной привилегии: запросите её через app.request_temp_privilege (не запрошена или срок истёк)', v_op
      USING ERRCODE = '42501';
  END IF;
  RETURN OLD;
END
$$;


ALTER FUNCTION audit.enforce_temp_privilege() OWNER TO security_admin;

--
-- Name: fn_audit_row(); Type: FUNCTION; Schema: audit; Owner: security_admin
--

CREATE FUNCTION audit.fn_audit_row() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'app', 'public', 'pg_temp'
    AS $$
BEGIN
  INSERT INTO audit.audit_log (event_time, db_user, table_name, operation, row_old, row_new)
  VALUES (
    now(),
    session_user::name,
    TG_TABLE_SCHEMA || '.' || TG_TABLE_NAME,
    left(TG_OP, 1),                                  
    CASE WHEN TG_OP IN ('UPDATE','DELETE') THEN to_jsonb(OLD) END,
    CASE WHEN TG_OP IN ('INSERT','UPDATE') THEN to_jsonb(NEW) END
  );
  RETURN NULL;                                        -- AFTER-триггер, возвращаемое значение игнорируется
END
$$;


ALTER FUNCTION audit.fn_audit_row() OWNER TO security_admin;

--
-- Name: FUNCTION fn_audit_row(); Type: COMMENT; Schema: audit; Owner: security_admin
--

COMMENT ON FUNCTION audit.fn_audit_row() IS 'Аудит изменений строк: пишет в audit.audit_log от имени security_admin (SECURITY DEFINER)';


--
-- Name: has_temp_privilege(text); Type: FUNCTION; Schema: audit; Owner: security_admin
--

CREATE FUNCTION audit.has_temp_privilege(p_operation text) RETURNS boolean
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'audit', 'pg_temp'
    AS $$
  SELECT EXISTS (
    SELECT 1 FROM audit.temp_access_log l
     WHERE l.caller_role = session_user
       AND l.operation   = p_operation
       AND l.granted
       AND l.expires_at  > clock_timestamp()
  );
$$;


ALTER FUNCTION audit.has_temp_privilege(p_operation text) OWNER TO security_admin;

--
-- Name: log_change(); Type: FUNCTION; Schema: audit; Owner: postgres
--

CREATE FUNCTION audit.log_change() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'app', 'public', 'pg_temp'
    AS $$
DECLARE
    v_old jsonb;
    v_new jsonb;
BEGIN
    IF TG_OP IN ('UPDATE', 'DELETE') THEN
        v_old := to_jsonb(OLD) - 'bank_details';
    END IF;
    IF TG_OP IN ('INSERT', 'UPDATE') THEN
        v_new := to_jsonb(NEW) - 'bank_details';
    END IF;

    INSERT INTO audit.audit_log (table_name, operation, row_old, row_new)
    VALUES (TG_TABLE_SCHEMA || '.' || TG_TABLE_NAME, left(TG_OP, 1), v_old, v_new);

    RETURN NULL;
END;
$$;


ALTER FUNCTION audit.log_change() OWNER TO postgres;

--
-- Name: log_function_call(character varying, jsonb, boolean, character varying); Type: FUNCTION; Schema: audit; Owner: security_admin
--

CREATE FUNCTION audit.log_function_call(p_func character varying, p_params jsonb, p_success boolean, p_error character varying DEFAULT NULL::character varying) RETURNS void
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'audit', 'pg_temp'
    AS $$
  INSERT INTO audit.function_calls(function_name, caller_role, input_params, success, error_message)
  VALUES (p_func,
          COALESCE(NULLIF(current_setting('role'), 'none'), session_user),
          p_params, p_success, p_error);
$$;


ALTER FUNCTION audit.log_function_call(p_func character varying, p_params jsonb, p_success boolean, p_error character varying) OWNER TO security_admin;

--
-- Name: log_login(); Type: FUNCTION; Schema: audit; Owner: security_admin
--

CREATE FUNCTION audit.log_login() RETURNS void
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'audit'
    AS $$
  INSERT INTO audit.login_log (login_time, username, client_ip)
  VALUES (now(), session_user, inet_client_addr());
$$;


ALTER FUNCTION audit.log_login() OWNER TO security_admin;

--
-- Name: log_row_change(); Type: FUNCTION; Schema: audit; Owner: security_admin
--

CREATE FUNCTION audit.log_row_change() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
DECLARE
  v_old     jsonb := to_jsonb(OLD);
  v_new     jsonb;
  v_changed text[];
BEGIN
  IF TG_OP = 'UPDATE' THEN
    v_new := to_jsonb(NEW);
    SELECT array_agg(n.key ORDER BY n.key) INTO v_changed
      FROM jsonb_each(v_new) AS n
     WHERE v_old -> n.key IS DISTINCT FROM n.value;
    IF v_changed IS NULL THEN
      RETURN NULL;                      
    END IF;
  END IF;

  INSERT INTO audit.row_change_log
         (db_user, effective_role, actor_id, segment_id, table_name, operation,
          row_pk, row_old, row_new, changed_cols)
  VALUES (session_user,
          current_setting('role', true),
          NULLIF(current_setting('app.actor_id', true), '')::int,
          (v_old ->> 'segment_id')::smallint,
          TG_TABLE_NAME, TG_OP,
          v_old ->> TG_ARGV[0],
          audit.mask_row(TG_TABLE_NAME, v_old),
          audit.mask_row(TG_TABLE_NAME, v_new),
          v_changed);
  RETURN NULL;
END
$$;


ALTER FUNCTION audit.log_row_change() OWNER TO security_admin;

--
-- Name: log_session_start(); Type: FUNCTION; Schema: audit; Owner: security_admin
--

CREATE FUNCTION audit.log_session_start() RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
BEGIN
    INSERT INTO audit.login_log (login_time, username, client_ip)
    SELECT COALESCE(backend_start, clock_timestamp()), session_user, client_addr
    FROM pg_stat_activity
    WHERE pid = pg_backend_pid()
    ON CONFLICT (username, login_time) DO NOTHING;
END;
$$;


ALTER FUNCTION audit.log_session_start() OWNER TO security_admin;

--
-- Name: log_user_login(); Type: FUNCTION; Schema: audit; Owner: security_admin
--

CREATE FUNCTION audit.log_user_login() RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
BEGIN
    INSERT INTO audit.login_log (username, client_ip)
    VALUES (current_user, inet_client_addr());
END;
$$;


ALTER FUNCTION audit.log_user_login() OWNER TO security_admin;

--
-- Name: mask_row(text, jsonb); Type: FUNCTION; Schema: audit; Owner: security_admin
--

CREATE FUNCTION audit.mask_row(p_table text, p_row jsonb) RETURNS jsonb
    LANGUAGE plpgsql IMMUTABLE
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
DECLARE
  v_mask text[] := CASE p_table WHEN 'employee' THEN ARRAY['salary']
                                WHEN 'supplier' THEN ARRAY['bank_details']
                                ELSE ARRAY[]::text[] END;
  v_hash text[] := CASE p_table WHEN 'employee' THEN ARRAY['email']
                                WHEN 'supplier' THEN ARRAY['contact_email']
                                ELSE ARRAY[]::text[] END;
  v_col  text;
  v_res  jsonb := p_row;
BEGIN
  IF p_row IS NULL THEN
    RETURN NULL;
  END IF;

  FOREACH v_col IN ARRAY v_mask LOOP
    IF v_res ? v_col AND jsonb_typeof(v_res -> v_col) <> 'null' THEN
      v_res := jsonb_set(v_res, ARRAY[v_col], to_jsonb('***'::text));
    END IF;
  END LOOP;

  FOREACH v_col IN ARRAY v_hash LOOP
    IF v_res ? v_col AND jsonb_typeof(v_res -> v_col) <> 'null' THEN
      v_res := jsonb_set(v_res, ARRAY[v_col],
                 to_jsonb('sha256:' ||
                   left(encode(sha256(convert_to(v_res ->> v_col, 'UTF8')), 'hex'), 16)));
    END IF;
  END LOOP;

  RETURN v_res;
END
$$;


ALTER FUNCTION audit.mask_row(p_table text, p_row jsonb) OWNER TO security_admin;

--
-- Name: trg_cert_period(); Type: FUNCTION; Schema: stg; Owner: postgres
--

CREATE FUNCTION stg.trg_cert_period() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  IF NEW.valid_until <= NEW.issued_at OR NEW.valid_until > NEW.issued_at + 1825 THEN
    RAISE EXCEPTION 'Срок действия (%) должен быть позже даты выдачи (%) и не дальше 5 лет',
      NEW.valid_until, NEW.issued_at
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END $$;


ALTER FUNCTION stg.trg_cert_period() OWNER TO postgres;

SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: employee; Type: TABLE; Schema: app; Owner: ddl_admin
--

CREATE TABLE app.employee (
    employee_id integer NOT NULL,
    email text NOT NULL,
    department text NOT NULL,
    salary numeric(12,2),
    last_name character varying(50) NOT NULL,
    name character varying(50) NOT NULL,
    segment_id smallint NOT NULL,
    CONSTRAINT chk_employee_last_name CHECK (((last_name)::text ~ '^[A-Za-zА-ЯЁа-яё -]+$'::text)),
    CONSTRAINT chk_employee_name CHECK (((name)::text ~ '^[A-Za-zА-ЯЁа-яё -]+$'::text)),
    CONSTRAINT employee_salary_check CHECK ((salary >= (0)::numeric))
);

ALTER TABLE ONLY app.employee FORCE ROW LEVEL SECURITY;


ALTER TABLE app.employee OWNER TO ddl_admin;

--
-- Name: employee_employee_id_seq; Type: SEQUENCE; Schema: app; Owner: ddl_admin
--

ALTER TABLE app.employee ALTER COLUMN employee_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME app.employee_employee_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: formula; Type: TABLE; Schema: app; Owner: ddl_admin
--

CREATE TABLE app.formula (
    formula_id integer NOT NULL,
    fragrance_id integer NOT NULL,
    version smallint NOT NULL,
    status text DEFAULT 'draft'::text NOT NULL,
    author_id integer NOT NULL,
    segment_id smallint NOT NULL,
    CONSTRAINT formula_status_check CHECK ((status = ANY (ARRAY['draft'::text, 'approved'::text, 'archived'::text]))),
    CONSTRAINT formula_version_check CHECK ((version > 0))
);

ALTER TABLE ONLY app.formula FORCE ROW LEVEL SECURITY;


ALTER TABLE app.formula OWNER TO ddl_admin;

--
-- Name: formula_formula_id_seq; Type: SEQUENCE; Schema: app; Owner: ddl_admin
--

ALTER TABLE app.formula ALTER COLUMN formula_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME app.formula_formula_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: formula_item; Type: TABLE; Schema: app; Owner: ddl_admin
--

CREATE TABLE app.formula_item (
    formula_id integer NOT NULL,
    material_id integer NOT NULL,
    percent numeric(6,3) NOT NULL,
    segment_id smallint NOT NULL,
    CONSTRAINT formula_item_percent_check CHECK (((percent > (0)::numeric) AND (percent <= (100)::numeric)))
);

ALTER TABLE ONLY app.formula_item FORCE ROW LEVEL SECURITY;


ALTER TABLE app.formula_item OWNER TO ddl_admin;

--
-- Name: TABLE formula_item; Type: COMMENT; Schema: app; Owner: ddl_admin
--

COMMENT ON TABLE app.formula_item IS 'Состав рецептуры (Restricted, коммерческая тайна)';


--
-- Name: fragrance; Type: TABLE; Schema: app; Owner: ddl_admin
--

CREATE TABLE app.fragrance (
    fragrance_id integer NOT NULL,
    name text NOT NULL,
    family_id smallint NOT NULL,
    launch_date date
);


ALTER TABLE app.fragrance OWNER TO ddl_admin;

--
-- Name: fragrance_fragrance_id_seq; Type: SEQUENCE; Schema: app; Owner: ddl_admin
--

ALTER TABLE app.fragrance ALTER COLUMN fragrance_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME app.fragrance_fragrance_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: perf_batch; Type: TABLE; Schema: app; Owner: postgres
--

CREATE TABLE app.perf_batch (
    batch_id integer NOT NULL,
    segment_id smallint,
    produced_at date,
    qty_kg numeric
);


ALTER TABLE app.perf_batch OWNER TO postgres;

--
-- Name: perf_formula; Type: TABLE; Schema: app; Owner: postgres
--

CREATE TABLE app.perf_formula (
    formula_id integer NOT NULL,
    segment_id smallint,
    status text,
    note text
);


ALTER TABLE app.perf_formula OWNER TO postgres;

--
-- Name: production_batch; Type: TABLE; Schema: app; Owner: ddl_admin
--

CREATE TABLE app.production_batch (
    batch_id integer NOT NULL,
    formula_id integer NOT NULL,
    batch_code character varying(20) NOT NULL,
    produced_at date NOT NULL,
    qty_kg numeric(10,2) NOT NULL,
    supervisor_id integer NOT NULL,
    segment_id smallint NOT NULL,
    CONSTRAINT production_batch_qty_kg_check CHECK ((qty_kg > (0)::numeric))
);

ALTER TABLE ONLY app.production_batch FORCE ROW LEVEL SECURITY;


ALTER TABLE app.production_batch OWNER TO ddl_admin;

--
-- Name: production_batch_batch_id_seq; Type: SEQUENCE; Schema: app; Owner: ddl_admin
--

ALTER TABLE app.production_batch ALTER COLUMN batch_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME app.production_batch_batch_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: quality_certificate; Type: TABLE; Schema: app; Owner: ddl_admin
--

CREATE TABLE app.quality_certificate (
    cert_id integer NOT NULL,
    batch_id integer NOT NULL,
    cert_type_id smallint NOT NULL,
    cert_number character varying(30) NOT NULL,
    issued_at date NOT NULL,
    valid_until date NOT NULL,
    result text NOT NULL,
    segment_id smallint NOT NULL,
    CONSTRAINT chk_cert_max_period CHECK ((valid_until <= (issued_at + 1825))),
    CONSTRAINT quality_certificate_check CHECK ((valid_until > issued_at)),
    CONSTRAINT quality_certificate_result_check CHECK ((result = ANY (ARRAY['passed'::text, 'failed'::text])))
);

ALTER TABLE ONLY app.quality_certificate FORCE ROW LEVEL SECURITY;


ALTER TABLE app.quality_certificate OWNER TO ddl_admin;

--
-- Name: quality_certificate_cert_id_seq; Type: SEQUENCE; Schema: app; Owner: ddl_admin
--

ALTER TABLE app.quality_certificate ALTER COLUMN cert_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME app.quality_certificate_cert_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: raw_material; Type: TABLE; Schema: app; Owner: ddl_admin
--

CREATE TABLE app.raw_material (
    material_id integer NOT NULL,
    inci_name text NOT NULL,
    cas_number character varying(12) NOT NULL,
    unit_id smallint NOT NULL,
    is_allergen boolean DEFAULT false NOT NULL,
    CONSTRAINT raw_material_cas_number_check CHECK (((cas_number)::text ~ '^\d{2,7}-\d{2}-\d$'::text))
);


ALTER TABLE app.raw_material OWNER TO ddl_admin;

--
-- Name: raw_material_material_id_seq; Type: SEQUENCE; Schema: app; Owner: ddl_admin
--

ALTER TABLE app.raw_material ALTER COLUMN material_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME app.raw_material_material_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: supplier; Type: TABLE; Schema: app; Owner: app_owner
--

CREATE TABLE app.supplier (
    supplier_id integer NOT NULL,
    name text NOT NULL,
    country_code character(2) NOT NULL,
    contact_email text,
    bank_details bytea,
    segment_id smallint NOT NULL,
    CONSTRAINT supplier_contact_email_check CHECK ((contact_email ~ '^[^@]+@[^@]+$'::text)),
    CONSTRAINT supplier_country_code_check CHECK ((country_code ~ '^[A-Z]{2}$'::text))
);

ALTER TABLE ONLY app.supplier FORCE ROW LEVEL SECURITY;


ALTER TABLE app.supplier OWNER TO app_owner;

--
-- Name: supplier_material; Type: TABLE; Schema: app; Owner: ddl_admin
--

CREATE TABLE app.supplier_material (
    supplier_id integer NOT NULL,
    material_id integer NOT NULL,
    price numeric(12,2) NOT NULL,
    lead_time_days smallint NOT NULL,
    segment_id smallint NOT NULL,
    CONSTRAINT supplier_material_lead_time_days_check CHECK ((lead_time_days >= 0)),
    CONSTRAINT supplier_material_price_check CHECK ((price > (0)::numeric))
);

ALTER TABLE ONLY app.supplier_material FORCE ROW LEVEL SECURITY;


ALTER TABLE app.supplier_material OWNER TO ddl_admin;

--
-- Name: supplier_supplier_id_seq; Type: SEQUENCE; Schema: app; Owner: app_owner
--

ALTER TABLE app.supplier ALTER COLUMN supplier_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME app.supplier_supplier_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: v_batch_summary; Type: VIEW; Schema: app; Owner: dml_admin
--

CREATE VIEW app.v_batch_summary WITH (security_barrier='true') AS
 SELECT segment_id,
    count(*) AS batches,
    sum(qty_kg) AS total_qty_kg,
    round(avg(qty_kg), 2) AS avg_qty_kg
   FROM app.production_batch
  GROUP BY segment_id
 HAVING (count(*) >= 2);


ALTER VIEW app.v_batch_summary OWNER TO dml_admin;

--
-- Name: v_employee_work; Type: VIEW; Schema: app; Owner: ddl_admin
--

CREATE VIEW app.v_employee_work WITH (security_invoker='true') AS
 SELECT employee_id,
    last_name,
    name,
    department,
    segment_id
   FROM app.employee
  WHERE (department = ANY (ARRAY['R&D'::text, 'Production'::text, 'QA'::text, 'Purchasing'::text]))
  WITH CASCADED CHECK OPTION;


ALTER VIEW app.v_employee_work OWNER TO ddl_admin;

--
-- Name: v_formula_summary; Type: VIEW; Schema: app; Owner: dml_admin
--

CREATE VIEW app.v_formula_summary WITH (security_barrier='true') AS
 SELECT segment_id,
    count(*) AS formulas,
    count(*) FILTER (WHERE (status = 'approved'::text)) AS approved,
    count(*) FILTER (WHERE (status = 'draft'::text)) AS draft,
    count(*) FILTER (WHERE (status = 'archived'::text)) AS archived
   FROM app.formula
  GROUP BY segment_id
 HAVING (count(*) >= 2);


ALTER VIEW app.v_formula_summary OWNER TO dml_admin;

--
-- Name: audit_log; Type: TABLE; Schema: audit; Owner: security_admin
--

CREATE TABLE audit.audit_log (
    audit_id bigint NOT NULL,
    event_time timestamp with time zone DEFAULT now() NOT NULL,
    db_user name DEFAULT SESSION_USER NOT NULL,
    table_name text NOT NULL,
    operation character(1) NOT NULL,
    row_old jsonb,
    row_new jsonb,
    CONSTRAINT audit_log_operation_check CHECK ((operation = ANY (ARRAY['I'::bpchar, 'U'::bpchar, 'D'::bpchar])))
);


ALTER TABLE audit.audit_log OWNER TO security_admin;

--
-- Name: TABLE audit_log; Type: COMMENT; Schema: audit; Owner: security_admin
--

COMMENT ON TABLE audit.audit_log IS 'Журнал изменений данных (INSERT/UPDATE/DELETE) [Restricted]';


--
-- Name: audit_log_audit_id_seq; Type: SEQUENCE; Schema: audit; Owner: security_admin
--

ALTER TABLE audit.audit_log ALTER COLUMN audit_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME audit.audit_log_audit_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: function_calls; Type: TABLE; Schema: audit; Owner: security_admin
--

CREATE TABLE audit.function_calls (
    call_id bigint NOT NULL,
    call_time timestamp with time zone DEFAULT now() NOT NULL,
    function_name character varying(100) NOT NULL,
    caller_role name NOT NULL,
    input_params jsonb,
    success boolean NOT NULL,
    error_message character varying(500)
);


ALTER TABLE audit.function_calls OWNER TO security_admin;

--
-- Name: function_calls_call_id_seq; Type: SEQUENCE; Schema: audit; Owner: security_admin
--

ALTER TABLE audit.function_calls ALTER COLUMN call_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME audit.function_calls_call_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: login_log; Type: TABLE; Schema: audit; Owner: security_admin
--

CREATE TABLE audit.login_log (
    login_id bigint NOT NULL,
    login_time timestamp with time zone DEFAULT now() NOT NULL,
    username name NOT NULL,
    client_ip inet
);


ALTER TABLE audit.login_log OWNER TO security_admin;

--
-- Name: TABLE login_log; Type: COMMENT; Schema: audit; Owner: security_admin
--

COMMENT ON TABLE audit.login_log IS 'Журнал подключений пользователей [Restricted]';


--
-- Name: COLUMN login_log.login_time; Type: COMMENT; Schema: audit; Owner: security_admin
--

COMMENT ON COLUMN audit.login_log.login_time IS 'Время входа [Restricted]';


--
-- Name: COLUMN login_log.username; Type: COMMENT; Schema: audit; Owner: security_admin
--

COMMENT ON COLUMN audit.login_log.username IS 'Логин-роль (session_user) [Internal]';


--
-- Name: COLUMN login_log.client_ip; Type: COMMENT; Schema: audit; Owner: security_admin
--

COMMENT ON COLUMN audit.login_log.client_ip IS 'IP клиента, NULL при подключении через Unix-сокет [Restricted]';


--
-- Name: login_log_login_id_seq; Type: SEQUENCE; Schema: audit; Owner: security_admin
--

ALTER TABLE audit.login_log ALTER COLUMN login_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME audit.login_log_login_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: row_change_log; Type: TABLE; Schema: audit; Owner: security_admin
--

CREATE TABLE audit.row_change_log (
    change_id bigint NOT NULL,
    changed_at timestamp with time zone DEFAULT now() NOT NULL,
    db_user name NOT NULL,
    effective_role text,
    actor_id integer,
    segment_id smallint,
    table_name character varying(63) NOT NULL,
    operation character varying(7) NOT NULL,
    row_pk text,
    row_old jsonb,
    row_new jsonb,
    changed_cols text[],
    txid bigint DEFAULT txid_current(),
    CONSTRAINT row_change_log_operation_check CHECK (((operation)::text = ANY ((ARRAY['UPDATE'::character varying, 'DELETE'::character varying, 'ARCHIVE'::character varying])::text[])))
);


ALTER TABLE audit.row_change_log OWNER TO security_admin;

--
-- Name: row_change_log_archive; Type: TABLE; Schema: audit; Owner: security_admin
--

CREATE TABLE audit.row_change_log_archive (
    change_id bigint NOT NULL,
    changed_at timestamp with time zone NOT NULL,
    db_user name NOT NULL,
    effective_role text,
    actor_id integer,
    segment_id smallint,
    table_name character varying(63) NOT NULL,
    operation character varying(7) NOT NULL,
    row_pk text,
    row_old jsonb,
    row_new jsonb,
    changed_cols text[],
    txid bigint,
    archived_at timestamp with time zone DEFAULT now() NOT NULL
);


ALTER TABLE audit.row_change_log_archive OWNER TO security_admin;

--
-- Name: row_change_log_change_id_seq; Type: SEQUENCE; Schema: audit; Owner: security_admin
--

ALTER TABLE audit.row_change_log ALTER COLUMN change_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME audit.row_change_log_change_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: temp_access_log; Type: TABLE; Schema: audit; Owner: security_admin
--

CREATE TABLE audit.temp_access_log (
    log_id bigint NOT NULL,
    request_time timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    caller_role name NOT NULL,
    operation text NOT NULL,
    requested_minutes integer,
    expires_at timestamp with time zone,
    granted boolean NOT NULL,
    deny_reason text,
    CONSTRAINT temp_access_log_check CHECK ((granted = (expires_at IS NOT NULL)))
);


ALTER TABLE audit.temp_access_log OWNER TO security_admin;

--
-- Name: temp_access_log_log_id_seq; Type: SEQUENCE; Schema: audit; Owner: security_admin
--

ALTER TABLE audit.temp_access_log ALTER COLUMN log_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME audit.temp_access_log_log_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: temp_privilege_policy; Type: TABLE; Schema: audit; Owner: security_admin
--

CREATE TABLE audit.temp_privilege_policy (
    role_name name NOT NULL,
    operation text NOT NULL,
    max_minutes integer NOT NULL,
    CONSTRAINT temp_privilege_policy_max_minutes_check CHECK (((max_minutes >= 1) AND (max_minutes <= 240)))
);


ALTER TABLE audit.temp_privilege_policy OWNER TO security_admin;

--
-- Name: cert_type; Type: TABLE; Schema: ref; Owner: ddl_admin
--

CREATE TABLE ref.cert_type (
    cert_type_id smallint NOT NULL,
    code character varying(20) NOT NULL,
    name text NOT NULL
);


ALTER TABLE ref.cert_type OWNER TO ddl_admin;

--
-- Name: cert_type_cert_type_id_seq; Type: SEQUENCE; Schema: ref; Owner: ddl_admin
--

ALTER TABLE ref.cert_type ALTER COLUMN cert_type_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME ref.cert_type_cert_type_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: olfactory_family; Type: TABLE; Schema: ref; Owner: ddl_admin
--

CREATE TABLE ref.olfactory_family (
    family_id smallint NOT NULL,
    name character varying(50) NOT NULL
);


ALTER TABLE ref.olfactory_family OWNER TO ddl_admin;

--
-- Name: olfactory_family_family_id_seq; Type: SEQUENCE; Schema: ref; Owner: ddl_admin
--

ALTER TABLE ref.olfactory_family ALTER COLUMN family_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME ref.olfactory_family_family_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: role_segment; Type: TABLE; Schema: ref; Owner: security_admin
--

CREATE TABLE ref.role_segment (
    role_name name NOT NULL,
    segment_id smallint NOT NULL
);


ALTER TABLE ref.role_segment OWNER TO security_admin;

--
-- Name: segment; Type: TABLE; Schema: ref; Owner: ddl_admin
--

CREATE TABLE ref.segment (
    segment_id smallint NOT NULL,
    code character varying(10) NOT NULL,
    name character varying(100) NOT NULL
);


ALTER TABLE ref.segment OWNER TO ddl_admin;

--
-- Name: segment_segment_id_seq; Type: SEQUENCE; Schema: ref; Owner: ddl_admin
--

ALTER TABLE ref.segment ALTER COLUMN segment_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME ref.segment_segment_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: unit; Type: TABLE; Schema: ref; Owner: ddl_admin
--

CREATE TABLE ref.unit (
    unit_id smallint NOT NULL,
    code character varying(10) NOT NULL,
    name text NOT NULL
);


ALTER TABLE ref.unit OWNER TO ddl_admin;

--
-- Name: unit_unit_id_seq; Type: SEQUENCE; Schema: ref; Owner: ddl_admin
--

ALTER TABLE ref.unit ALTER COLUMN unit_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME ref.unit_unit_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: cert_base; Type: TABLE; Schema: stg; Owner: postgres
--

CREATE TABLE stg.cert_base (
    id integer NOT NULL,
    issued_at date NOT NULL,
    valid_until date NOT NULL
);


ALTER TABLE stg.cert_base OWNER TO postgres;

--
-- Name: cert_base_id_seq; Type: SEQUENCE; Schema: stg; Owner: postgres
--

ALTER TABLE stg.cert_base ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME stg.cert_base_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: cert_check; Type: TABLE; Schema: stg; Owner: postgres
--

CREATE TABLE stg.cert_check (
    id integer NOT NULL,
    issued_at date NOT NULL,
    valid_until date NOT NULL,
    CONSTRAINT chk_cert_period CHECK (((valid_until > issued_at) AND (valid_until <= (issued_at + 1825))))
);


ALTER TABLE stg.cert_check OWNER TO postgres;

--
-- Name: cert_check_id_seq; Type: SEQUENCE; Schema: stg; Owner: postgres
--

ALTER TABLE stg.cert_check ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME stg.cert_check_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: cert_trigger; Type: TABLE; Schema: stg; Owner: postgres
--

CREATE TABLE stg.cert_trigger (
    id integer NOT NULL,
    issued_at date NOT NULL,
    valid_until date NOT NULL
);


ALTER TABLE stg.cert_trigger OWNER TO postgres;

--
-- Name: cert_trigger_id_seq; Type: SEQUENCE; Schema: stg; Owner: postgres
--

ALTER TABLE stg.cert_trigger ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME stg.cert_trigger_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: employee_import; Type: TABLE; Schema: stg; Owner: postgres
--

CREATE TABLE stg.employee_import (
    import_id integer NOT NULL,
    full_name character varying(150) NOT NULL,
    email character varying(100),
    department character varying(50),
    salary numeric(12,2),
    loaded_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT employee_import_salary_check CHECK ((salary > (0)::numeric))
);


ALTER TABLE stg.employee_import OWNER TO postgres;

--
-- Name: employee_import_import_id_seq; Type: SEQUENCE; Schema: stg; Owner: postgres
--

ALTER TABLE stg.employee_import ALTER COLUMN import_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME stg.employee_import_import_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: employee employee_email_key; Type: CONSTRAINT; Schema: app; Owner: ddl_admin
--

ALTER TABLE ONLY app.employee
    ADD CONSTRAINT employee_email_key UNIQUE (email);


--
-- Name: employee employee_pkey; Type: CONSTRAINT; Schema: app; Owner: ddl_admin
--

ALTER TABLE ONLY app.employee
    ADD CONSTRAINT employee_pkey PRIMARY KEY (employee_id);


--
-- Name: formula formula_fragrance_id_version_key; Type: CONSTRAINT; Schema: app; Owner: ddl_admin
--

ALTER TABLE ONLY app.formula
    ADD CONSTRAINT formula_fragrance_id_version_key UNIQUE (fragrance_id, version);


--
-- Name: formula_item formula_item_pkey; Type: CONSTRAINT; Schema: app; Owner: ddl_admin
--

ALTER TABLE ONLY app.formula_item
    ADD CONSTRAINT formula_item_pkey PRIMARY KEY (formula_id, material_id);


--
-- Name: formula formula_pkey; Type: CONSTRAINT; Schema: app; Owner: ddl_admin
--

ALTER TABLE ONLY app.formula
    ADD CONSTRAINT formula_pkey PRIMARY KEY (formula_id);


--
-- Name: fragrance fragrance_name_key; Type: CONSTRAINT; Schema: app; Owner: ddl_admin
--

ALTER TABLE ONLY app.fragrance
    ADD CONSTRAINT fragrance_name_key UNIQUE (name);


--
-- Name: fragrance fragrance_pkey; Type: CONSTRAINT; Schema: app; Owner: ddl_admin
--

ALTER TABLE ONLY app.fragrance
    ADD CONSTRAINT fragrance_pkey PRIMARY KEY (fragrance_id);


--
-- Name: perf_batch perf_batch_pkey; Type: CONSTRAINT; Schema: app; Owner: postgres
--

ALTER TABLE ONLY app.perf_batch
    ADD CONSTRAINT perf_batch_pkey PRIMARY KEY (batch_id);


--
-- Name: perf_formula perf_formula_pkey; Type: CONSTRAINT; Schema: app; Owner: postgres
--

ALTER TABLE ONLY app.perf_formula
    ADD CONSTRAINT perf_formula_pkey PRIMARY KEY (formula_id);


--
-- Name: production_batch production_batch_batch_code_key; Type: CONSTRAINT; Schema: app; Owner: ddl_admin
--

ALTER TABLE ONLY app.production_batch
    ADD CONSTRAINT production_batch_batch_code_key UNIQUE (batch_code);


--
-- Name: production_batch production_batch_pkey; Type: CONSTRAINT; Schema: app; Owner: ddl_admin
--

ALTER TABLE ONLY app.production_batch
    ADD CONSTRAINT production_batch_pkey PRIMARY KEY (batch_id);


--
-- Name: quality_certificate quality_certificate_cert_number_key; Type: CONSTRAINT; Schema: app; Owner: ddl_admin
--

ALTER TABLE ONLY app.quality_certificate
    ADD CONSTRAINT quality_certificate_cert_number_key UNIQUE (cert_number);


--
-- Name: quality_certificate quality_certificate_pkey; Type: CONSTRAINT; Schema: app; Owner: ddl_admin
--

ALTER TABLE ONLY app.quality_certificate
    ADD CONSTRAINT quality_certificate_pkey PRIMARY KEY (cert_id);


--
-- Name: raw_material raw_material_cas_number_key; Type: CONSTRAINT; Schema: app; Owner: ddl_admin
--

ALTER TABLE ONLY app.raw_material
    ADD CONSTRAINT raw_material_cas_number_key UNIQUE (cas_number);


--
-- Name: raw_material raw_material_inci_name_key; Type: CONSTRAINT; Schema: app; Owner: ddl_admin
--

ALTER TABLE ONLY app.raw_material
    ADD CONSTRAINT raw_material_inci_name_key UNIQUE (inci_name);


--
-- Name: raw_material raw_material_pkey; Type: CONSTRAINT; Schema: app; Owner: ddl_admin
--

ALTER TABLE ONLY app.raw_material
    ADD CONSTRAINT raw_material_pkey PRIMARY KEY (material_id);


--
-- Name: supplier_material supplier_material_pkey; Type: CONSTRAINT; Schema: app; Owner: ddl_admin
--

ALTER TABLE ONLY app.supplier_material
    ADD CONSTRAINT supplier_material_pkey PRIMARY KEY (supplier_id, material_id);


--
-- Name: supplier supplier_name_key; Type: CONSTRAINT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.supplier
    ADD CONSTRAINT supplier_name_key UNIQUE (name);


--
-- Name: supplier supplier_pkey; Type: CONSTRAINT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.supplier
    ADD CONSTRAINT supplier_pkey PRIMARY KEY (supplier_id);


--
-- Name: audit_log audit_log_pkey; Type: CONSTRAINT; Schema: audit; Owner: security_admin
--

ALTER TABLE ONLY audit.audit_log
    ADD CONSTRAINT audit_log_pkey PRIMARY KEY (audit_id);


--
-- Name: function_calls function_calls_pkey; Type: CONSTRAINT; Schema: audit; Owner: security_admin
--

ALTER TABLE ONLY audit.function_calls
    ADD CONSTRAINT function_calls_pkey PRIMARY KEY (call_id);


--
-- Name: login_log login_log_pkey; Type: CONSTRAINT; Schema: audit; Owner: security_admin
--

ALTER TABLE ONLY audit.login_log
    ADD CONSTRAINT login_log_pkey PRIMARY KEY (login_id);


--
-- Name: row_change_log_archive row_change_log_archive_pkey; Type: CONSTRAINT; Schema: audit; Owner: security_admin
--

ALTER TABLE ONLY audit.row_change_log_archive
    ADD CONSTRAINT row_change_log_archive_pkey PRIMARY KEY (change_id);


--
-- Name: row_change_log row_change_log_pkey; Type: CONSTRAINT; Schema: audit; Owner: security_admin
--

ALTER TABLE ONLY audit.row_change_log
    ADD CONSTRAINT row_change_log_pkey PRIMARY KEY (change_id);


--
-- Name: temp_access_log temp_access_log_pkey; Type: CONSTRAINT; Schema: audit; Owner: security_admin
--

ALTER TABLE ONLY audit.temp_access_log
    ADD CONSTRAINT temp_access_log_pkey PRIMARY KEY (log_id);


--
-- Name: temp_privilege_policy temp_privilege_policy_pkey; Type: CONSTRAINT; Schema: audit; Owner: security_admin
--

ALTER TABLE ONLY audit.temp_privilege_policy
    ADD CONSTRAINT temp_privilege_policy_pkey PRIMARY KEY (role_name, operation);


--
-- Name: cert_type cert_type_code_key; Type: CONSTRAINT; Schema: ref; Owner: ddl_admin
--

ALTER TABLE ONLY ref.cert_type
    ADD CONSTRAINT cert_type_code_key UNIQUE (code);


--
-- Name: cert_type cert_type_pkey; Type: CONSTRAINT; Schema: ref; Owner: ddl_admin
--

ALTER TABLE ONLY ref.cert_type
    ADD CONSTRAINT cert_type_pkey PRIMARY KEY (cert_type_id);


--
-- Name: olfactory_family olfactory_family_name_key; Type: CONSTRAINT; Schema: ref; Owner: ddl_admin
--

ALTER TABLE ONLY ref.olfactory_family
    ADD CONSTRAINT olfactory_family_name_key UNIQUE (name);


--
-- Name: olfactory_family olfactory_family_pkey; Type: CONSTRAINT; Schema: ref; Owner: ddl_admin
--

ALTER TABLE ONLY ref.olfactory_family
    ADD CONSTRAINT olfactory_family_pkey PRIMARY KEY (family_id);


--
-- Name: role_segment role_segment_pkey; Type: CONSTRAINT; Schema: ref; Owner: security_admin
--

ALTER TABLE ONLY ref.role_segment
    ADD CONSTRAINT role_segment_pkey PRIMARY KEY (role_name, segment_id);


--
-- Name: segment segment_code_key; Type: CONSTRAINT; Schema: ref; Owner: ddl_admin
--

ALTER TABLE ONLY ref.segment
    ADD CONSTRAINT segment_code_key UNIQUE (code);


--
-- Name: segment segment_pkey; Type: CONSTRAINT; Schema: ref; Owner: ddl_admin
--

ALTER TABLE ONLY ref.segment
    ADD CONSTRAINT segment_pkey PRIMARY KEY (segment_id);


--
-- Name: unit unit_code_key; Type: CONSTRAINT; Schema: ref; Owner: ddl_admin
--

ALTER TABLE ONLY ref.unit
    ADD CONSTRAINT unit_code_key UNIQUE (code);


--
-- Name: unit unit_pkey; Type: CONSTRAINT; Schema: ref; Owner: ddl_admin
--

ALTER TABLE ONLY ref.unit
    ADD CONSTRAINT unit_pkey PRIMARY KEY (unit_id);


--
-- Name: cert_base cert_base_pkey; Type: CONSTRAINT; Schema: stg; Owner: postgres
--

ALTER TABLE ONLY stg.cert_base
    ADD CONSTRAINT cert_base_pkey PRIMARY KEY (id);


--
-- Name: cert_check cert_check_pkey; Type: CONSTRAINT; Schema: stg; Owner: postgres
--

ALTER TABLE ONLY stg.cert_check
    ADD CONSTRAINT cert_check_pkey PRIMARY KEY (id);


--
-- Name: cert_trigger cert_trigger_pkey; Type: CONSTRAINT; Schema: stg; Owner: postgres
--

ALTER TABLE ONLY stg.cert_trigger
    ADD CONSTRAINT cert_trigger_pkey PRIMARY KEY (id);


--
-- Name: employee_import employee_import_pkey; Type: CONSTRAINT; Schema: stg; Owner: postgres
--

ALTER TABLE ONLY stg.employee_import
    ADD CONSTRAINT employee_import_pkey PRIMARY KEY (import_id);


--
-- Name: idx_batch_formula_id; Type: INDEX; Schema: app; Owner: ddl_admin
--

CREATE INDEX idx_batch_formula_id ON app.production_batch USING btree (formula_id);


--
-- Name: idx_batch_seg_produced; Type: INDEX; Schema: app; Owner: ddl_admin
--

CREATE INDEX idx_batch_seg_produced ON app.production_batch USING btree (segment_id, produced_at);


--
-- Name: idx_batch_supervisor_id; Type: INDEX; Schema: app; Owner: ddl_admin
--

CREATE INDEX idx_batch_supervisor_id ON app.production_batch USING btree (supervisor_id);


--
-- Name: idx_cert_batch_id; Type: INDEX; Schema: app; Owner: ddl_admin
--

CREATE INDEX idx_cert_batch_id ON app.quality_certificate USING btree (batch_id);


--
-- Name: idx_cert_cert_type_id; Type: INDEX; Schema: app; Owner: ddl_admin
--

CREATE INDEX idx_cert_cert_type_id ON app.quality_certificate USING btree (cert_type_id);


--
-- Name: idx_cert_seg_valid; Type: INDEX; Schema: app; Owner: ddl_admin
--

CREATE INDEX idx_cert_seg_valid ON app.quality_certificate USING btree (segment_id, valid_until);


--
-- Name: idx_employee_seg_dept; Type: INDEX; Schema: app; Owner: ddl_admin
--

CREATE INDEX idx_employee_seg_dept ON app.employee USING btree (segment_id, department);


--
-- Name: idx_formula_author_id; Type: INDEX; Schema: app; Owner: ddl_admin
--

CREATE INDEX idx_formula_author_id ON app.formula USING btree (author_id);


--
-- Name: idx_formula_item_material; Type: INDEX; Schema: app; Owner: ddl_admin
--

CREATE INDEX idx_formula_item_material ON app.formula_item USING btree (material_id);


--
-- Name: idx_formula_item_seg; Type: INDEX; Schema: app; Owner: ddl_admin
--

CREATE INDEX idx_formula_item_seg ON app.formula_item USING btree (segment_id, formula_id);


--
-- Name: idx_formula_seg_status; Type: INDEX; Schema: app; Owner: ddl_admin
--

CREATE INDEX idx_formula_seg_status ON app.formula USING btree (segment_id, status);


--
-- Name: idx_fragrance_family_id; Type: INDEX; Schema: app; Owner: ddl_admin
--

CREATE INDEX idx_fragrance_family_id ON app.fragrance USING btree (family_id);


--
-- Name: idx_perf_batch_seg_produced; Type: INDEX; Schema: app; Owner: postgres
--

CREATE INDEX idx_perf_batch_seg_produced ON app.perf_batch USING btree (segment_id, produced_at);


--
-- Name: idx_perf_formula_seg_status; Type: INDEX; Schema: app; Owner: postgres
--

CREATE INDEX idx_perf_formula_seg_status ON app.perf_formula USING btree (segment_id, status);


--
-- Name: idx_raw_material_unit_id; Type: INDEX; Schema: app; Owner: ddl_admin
--

CREATE INDEX idx_raw_material_unit_id ON app.raw_material USING btree (unit_id);


--
-- Name: idx_supp_material_seg; Type: INDEX; Schema: app; Owner: ddl_admin
--

CREATE INDEX idx_supp_material_seg ON app.supplier_material USING btree (segment_id, supplier_id);


--
-- Name: idx_supplier_material_material; Type: INDEX; Schema: app; Owner: ddl_admin
--

CREATE INDEX idx_supplier_material_material ON app.supplier_material USING btree (material_id);


--
-- Name: idx_supplier_seg_country; Type: INDEX; Schema: app; Owner: app_owner
--

CREATE INDEX idx_supplier_seg_country ON app.supplier USING btree (segment_id, country_code);


--
-- Name: ix_batch_formula; Type: INDEX; Schema: app; Owner: ddl_admin
--

CREATE INDEX ix_batch_formula ON app.production_batch USING btree (formula_id);


--
-- Name: ix_cert_batch; Type: INDEX; Schema: app; Owner: ddl_admin
--

CREATE INDEX ix_cert_batch ON app.quality_certificate USING btree (batch_id);


--
-- Name: ix_formula_fragrance; Type: INDEX; Schema: app; Owner: ddl_admin
--

CREATE INDEX ix_formula_fragrance ON app.formula USING btree (fragrance_id);


--
-- Name: ix_formula_item_material; Type: INDEX; Schema: app; Owner: ddl_admin
--

CREATE INDEX ix_formula_item_material ON app.formula_item USING btree (material_id);


--
-- Name: ix_supmat_material; Type: INDEX; Schema: app; Owner: ddl_admin
--

CREATE INDEX ix_supmat_material ON app.supplier_material USING btree (material_id);


--
-- Name: idx_audit_log_event_time; Type: INDEX; Schema: audit; Owner: security_admin
--

CREATE INDEX idx_audit_log_event_time ON audit.audit_log USING btree (event_time);


--
-- Name: idx_audit_log_table_name; Type: INDEX; Schema: audit; Owner: security_admin
--

CREATE INDEX idx_audit_log_table_name ON audit.audit_log USING btree (table_name);


--
-- Name: idx_login_log_login_time; Type: INDEX; Schema: audit; Owner: security_admin
--

CREATE INDEX idx_login_log_login_time ON audit.login_log USING btree (login_time);


--
-- Name: idx_login_log_username; Type: INDEX; Schema: audit; Owner: security_admin
--

CREATE INDEX idx_login_log_username ON audit.login_log USING btree (username);


--
-- Name: idx_rcl_changed_at; Type: INDEX; Schema: audit; Owner: security_admin
--

CREATE INDEX idx_rcl_changed_at ON audit.row_change_log USING btree (changed_at);


--
-- Name: idx_rcl_table_pk; Type: INDEX; Schema: audit; Owner: security_admin
--

CREATE INDEX idx_rcl_table_pk ON audit.row_change_log USING btree (table_name, row_pk);


--
-- Name: idx_rcla_changed_at; Type: INDEX; Schema: audit; Owner: security_admin
--

CREATE INDEX idx_rcla_changed_at ON audit.row_change_log_archive USING btree (changed_at);


--
-- Name: idx_tal_active; Type: INDEX; Schema: audit; Owner: security_admin
--

CREATE INDEX idx_tal_active ON audit.temp_access_log USING btree (caller_role, operation, expires_at);


--
-- Name: ix_audit_log_time; Type: INDEX; Schema: audit; Owner: security_admin
--

CREATE INDEX ix_audit_log_time ON audit.audit_log USING btree (event_time);


--
-- Name: ix_login_log_time; Type: INDEX; Schema: audit; Owner: security_admin
--

CREATE INDEX ix_login_log_time ON audit.login_log USING btree (login_time);


--
-- Name: ux_login_log_user_time; Type: INDEX; Schema: audit; Owner: security_admin
--

CREATE UNIQUE INDEX ux_login_log_user_time ON audit.login_log USING btree (username, login_time);


--
-- Name: employee trg_audit_employee; Type: TRIGGER; Schema: app; Owner: ddl_admin
--

CREATE TRIGGER trg_audit_employee AFTER INSERT OR DELETE OR UPDATE ON app.employee FOR EACH ROW EXECUTE FUNCTION audit.log_change();


--
-- Name: formula trg_audit_formula; Type: TRIGGER; Schema: app; Owner: ddl_admin
--

CREATE TRIGGER trg_audit_formula AFTER INSERT OR DELETE OR UPDATE ON app.formula FOR EACH ROW EXECUTE FUNCTION audit.log_change();


--
-- Name: formula_item trg_audit_formula_item; Type: TRIGGER; Schema: app; Owner: ddl_admin
--

CREATE TRIGGER trg_audit_formula_item AFTER INSERT OR DELETE OR UPDATE ON app.formula_item FOR EACH ROW EXECUTE FUNCTION audit.log_change();


--
-- Name: fragrance trg_audit_fragrance; Type: TRIGGER; Schema: app; Owner: ddl_admin
--

CREATE TRIGGER trg_audit_fragrance AFTER INSERT OR DELETE OR UPDATE ON app.fragrance FOR EACH ROW EXECUTE FUNCTION audit.log_change();


--
-- Name: supplier trg_audit_supplier; Type: TRIGGER; Schema: app; Owner: app_owner
--

CREATE TRIGGER trg_audit_supplier AFTER INSERT OR DELETE OR UPDATE ON app.supplier FOR EACH ROW EXECUTE FUNCTION audit.log_change();


--
-- Name: quality_certificate trg_certificate_jit_delete; Type: TRIGGER; Schema: app; Owner: ddl_admin
--

CREATE TRIGGER trg_certificate_jit_delete BEFORE DELETE ON app.quality_certificate FOR EACH ROW EXECUTE FUNCTION audit.enforce_temp_privilege('delete_certificate', 'app_writer');


--
-- Name: employee trg_employee_row_audit; Type: TRIGGER; Schema: app; Owner: ddl_admin
--

CREATE TRIGGER trg_employee_row_audit AFTER DELETE OR UPDATE ON app.employee FOR EACH ROW EXECUTE FUNCTION audit.log_row_change('employee_id');


--
-- Name: formula trg_formula_row_audit; Type: TRIGGER; Schema: app; Owner: ddl_admin
--

CREATE TRIGGER trg_formula_row_audit AFTER DELETE OR UPDATE ON app.formula FOR EACH ROW EXECUTE FUNCTION audit.log_row_change('formula_id');


--
-- Name: supplier trg_supplier_jit_delete; Type: TRIGGER; Schema: app; Owner: app_owner
--

CREATE TRIGGER trg_supplier_jit_delete BEFORE DELETE ON app.supplier FOR EACH ROW EXECUTE FUNCTION audit.enforce_temp_privilege('delete_supplier', 'app_writer');


--
-- Name: supplier trg_supplier_row_audit; Type: TRIGGER; Schema: app; Owner: app_owner
--

CREATE TRIGGER trg_supplier_row_audit AFTER DELETE OR UPDATE ON app.supplier FOR EACH ROW EXECUTE FUNCTION audit.log_row_change('supplier_id');


--
-- Name: cert_trigger t_cert_period; Type: TRIGGER; Schema: stg; Owner: postgres
--

CREATE TRIGGER t_cert_period BEFORE INSERT OR UPDATE ON stg.cert_trigger FOR EACH ROW EXECUTE FUNCTION stg.trg_cert_period();


--
-- Name: employee employee_segment_id_fkey; Type: FK CONSTRAINT; Schema: app; Owner: ddl_admin
--

ALTER TABLE ONLY app.employee
    ADD CONSTRAINT employee_segment_id_fkey FOREIGN KEY (segment_id) REFERENCES ref.segment(segment_id);


--
-- Name: formula formula_author_id_fkey; Type: FK CONSTRAINT; Schema: app; Owner: ddl_admin
--

ALTER TABLE ONLY app.formula
    ADD CONSTRAINT formula_author_id_fkey FOREIGN KEY (author_id) REFERENCES app.employee(employee_id);


--
-- Name: formula formula_fragrance_id_fkey; Type: FK CONSTRAINT; Schema: app; Owner: ddl_admin
--

ALTER TABLE ONLY app.formula
    ADD CONSTRAINT formula_fragrance_id_fkey FOREIGN KEY (fragrance_id) REFERENCES app.fragrance(fragrance_id);


--
-- Name: formula_item formula_item_formula_id_fkey; Type: FK CONSTRAINT; Schema: app; Owner: ddl_admin
--

ALTER TABLE ONLY app.formula_item
    ADD CONSTRAINT formula_item_formula_id_fkey FOREIGN KEY (formula_id) REFERENCES app.formula(formula_id) ON DELETE CASCADE;


--
-- Name: formula_item formula_item_material_id_fkey; Type: FK CONSTRAINT; Schema: app; Owner: ddl_admin
--

ALTER TABLE ONLY app.formula_item
    ADD CONSTRAINT formula_item_material_id_fkey FOREIGN KEY (material_id) REFERENCES app.raw_material(material_id);


--
-- Name: formula_item formula_item_segment_id_fkey; Type: FK CONSTRAINT; Schema: app; Owner: ddl_admin
--

ALTER TABLE ONLY app.formula_item
    ADD CONSTRAINT formula_item_segment_id_fkey FOREIGN KEY (segment_id) REFERENCES ref.segment(segment_id);


--
-- Name: formula formula_segment_id_fkey; Type: FK CONSTRAINT; Schema: app; Owner: ddl_admin
--

ALTER TABLE ONLY app.formula
    ADD CONSTRAINT formula_segment_id_fkey FOREIGN KEY (segment_id) REFERENCES ref.segment(segment_id);


--
-- Name: fragrance fragrance_family_id_fkey; Type: FK CONSTRAINT; Schema: app; Owner: ddl_admin
--

ALTER TABLE ONLY app.fragrance
    ADD CONSTRAINT fragrance_family_id_fkey FOREIGN KEY (family_id) REFERENCES ref.olfactory_family(family_id);


--
-- Name: production_batch production_batch_formula_id_fkey; Type: FK CONSTRAINT; Schema: app; Owner: ddl_admin
--

ALTER TABLE ONLY app.production_batch
    ADD CONSTRAINT production_batch_formula_id_fkey FOREIGN KEY (formula_id) REFERENCES app.formula(formula_id);


--
-- Name: production_batch production_batch_segment_id_fkey; Type: FK CONSTRAINT; Schema: app; Owner: ddl_admin
--

ALTER TABLE ONLY app.production_batch
    ADD CONSTRAINT production_batch_segment_id_fkey FOREIGN KEY (segment_id) REFERENCES ref.segment(segment_id);


--
-- Name: production_batch production_batch_supervisor_id_fkey; Type: FK CONSTRAINT; Schema: app; Owner: ddl_admin
--

ALTER TABLE ONLY app.production_batch
    ADD CONSTRAINT production_batch_supervisor_id_fkey FOREIGN KEY (supervisor_id) REFERENCES app.employee(employee_id);


--
-- Name: quality_certificate quality_certificate_batch_id_fkey; Type: FK CONSTRAINT; Schema: app; Owner: ddl_admin
--

ALTER TABLE ONLY app.quality_certificate
    ADD CONSTRAINT quality_certificate_batch_id_fkey FOREIGN KEY (batch_id) REFERENCES app.production_batch(batch_id);


--
-- Name: quality_certificate quality_certificate_cert_type_id_fkey; Type: FK CONSTRAINT; Schema: app; Owner: ddl_admin
--

ALTER TABLE ONLY app.quality_certificate
    ADD CONSTRAINT quality_certificate_cert_type_id_fkey FOREIGN KEY (cert_type_id) REFERENCES ref.cert_type(cert_type_id);


--
-- Name: quality_certificate quality_certificate_segment_id_fkey; Type: FK CONSTRAINT; Schema: app; Owner: ddl_admin
--

ALTER TABLE ONLY app.quality_certificate
    ADD CONSTRAINT quality_certificate_segment_id_fkey FOREIGN KEY (segment_id) REFERENCES ref.segment(segment_id);


--
-- Name: raw_material raw_material_unit_id_fkey; Type: FK CONSTRAINT; Schema: app; Owner: ddl_admin
--

ALTER TABLE ONLY app.raw_material
    ADD CONSTRAINT raw_material_unit_id_fkey FOREIGN KEY (unit_id) REFERENCES ref.unit(unit_id);


--
-- Name: supplier_material supplier_material_material_id_fkey; Type: FK CONSTRAINT; Schema: app; Owner: ddl_admin
--

ALTER TABLE ONLY app.supplier_material
    ADD CONSTRAINT supplier_material_material_id_fkey FOREIGN KEY (material_id) REFERENCES app.raw_material(material_id);


--
-- Name: supplier_material supplier_material_segment_id_fkey; Type: FK CONSTRAINT; Schema: app; Owner: ddl_admin
--

ALTER TABLE ONLY app.supplier_material
    ADD CONSTRAINT supplier_material_segment_id_fkey FOREIGN KEY (segment_id) REFERENCES ref.segment(segment_id);


--
-- Name: supplier_material supplier_material_supplier_id_fkey; Type: FK CONSTRAINT; Schema: app; Owner: ddl_admin
--

ALTER TABLE ONLY app.supplier_material
    ADD CONSTRAINT supplier_material_supplier_id_fkey FOREIGN KEY (supplier_id) REFERENCES app.supplier(supplier_id);


--
-- Name: supplier supplier_segment_id_fkey; Type: FK CONSTRAINT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.supplier
    ADD CONSTRAINT supplier_segment_id_fkey FOREIGN KEY (segment_id) REFERENCES ref.segment(segment_id);


--
-- Name: role_segment role_segment_segment_id_fkey; Type: FK CONSTRAINT; Schema: ref; Owner: security_admin
--

ALTER TABLE ONLY ref.role_segment
    ADD CONSTRAINT role_segment_segment_id_fkey FOREIGN KEY (segment_id) REFERENCES ref.segment(segment_id);


--
-- Name: employee emp_hide_hr; Type: POLICY; Schema: app; Owner: ddl_admin
--

CREATE POLICY emp_hide_hr ON app.employee AS RESTRICTIVE FOR SELECT TO app_reader USING ((department <> 'HR'::text));


--
-- Name: employee emp_seg_delete; Type: POLICY; Schema: app; Owner: ddl_admin
--

CREATE POLICY emp_seg_delete ON app.employee FOR DELETE TO app_owner, dml_admin USING ((segment_id = ( SELECT app.ctx_segment() AS ctx_segment)));


--
-- Name: employee emp_seg_insert; Type: POLICY; Schema: app; Owner: ddl_admin
--

CREATE POLICY emp_seg_insert ON app.employee FOR INSERT TO app_owner, dml_admin WITH CHECK ((segment_id = ( SELECT app.ctx_segment() AS ctx_segment)));


--
-- Name: employee emp_seg_select; Type: POLICY; Schema: app; Owner: ddl_admin
--

CREATE POLICY emp_seg_select ON app.employee FOR SELECT TO app_reader, app_owner, auditor, dml_admin USING (((CURRENT_USER = 'auditor'::name) OR (segment_id = ( SELECT app.ctx_segment() AS ctx_segment))));


--
-- Name: employee emp_seg_update; Type: POLICY; Schema: app; Owner: ddl_admin
--

CREATE POLICY emp_seg_update ON app.employee FOR UPDATE TO app_owner, dml_admin USING ((segment_id = ( SELECT app.ctx_segment() AS ctx_segment))) WITH CHECK ((segment_id = ( SELECT app.ctx_segment() AS ctx_segment)));


--
-- Name: employee; Type: ROW SECURITY; Schema: app; Owner: ddl_admin
--

ALTER TABLE app.employee ENABLE ROW LEVEL SECURITY;

--
-- Name: formula; Type: ROW SECURITY; Schema: app; Owner: ddl_admin
--

ALTER TABLE app.formula ENABLE ROW LEVEL SECURITY;

--
-- Name: formula_item; Type: ROW SECURITY; Schema: app; Owner: ddl_admin
--

ALTER TABLE app.formula_item ENABLE ROW LEVEL SECURITY;

--
-- Name: perf_batch; Type: ROW SECURITY; Schema: app; Owner: postgres
--

ALTER TABLE app.perf_batch ENABLE ROW LEVEL SECURITY;

--
-- Name: perf_formula; Type: ROW SECURITY; Schema: app; Owner: postgres
--

ALTER TABLE app.perf_formula ENABLE ROW LEVEL SECURITY;

--
-- Name: production_batch; Type: ROW SECURITY; Schema: app; Owner: ddl_admin
--

ALTER TABLE app.production_batch ENABLE ROW LEVEL SECURITY;

--
-- Name: quality_certificate; Type: ROW SECURITY; Schema: app; Owner: ddl_admin
--

ALTER TABLE app.quality_certificate ENABLE ROW LEVEL SECURITY;

--
-- Name: formula seg_delete; Type: POLICY; Schema: app; Owner: ddl_admin
--

CREATE POLICY seg_delete ON app.formula FOR DELETE TO app_writer, app_owner, dml_admin USING ((segment_id = ( SELECT app.ctx_segment() AS ctx_segment)));


--
-- Name: formula_item seg_delete; Type: POLICY; Schema: app; Owner: ddl_admin
--

CREATE POLICY seg_delete ON app.formula_item FOR DELETE TO app_writer, app_owner, dml_admin USING ((segment_id = ( SELECT app.ctx_segment() AS ctx_segment)));


--
-- Name: production_batch seg_delete; Type: POLICY; Schema: app; Owner: ddl_admin
--

CREATE POLICY seg_delete ON app.production_batch FOR DELETE TO app_writer, app_owner, dml_admin USING ((segment_id = ( SELECT app.ctx_segment() AS ctx_segment)));


--
-- Name: quality_certificate seg_delete; Type: POLICY; Schema: app; Owner: ddl_admin
--

CREATE POLICY seg_delete ON app.quality_certificate FOR DELETE TO app_writer, app_owner, dml_admin USING ((segment_id = ( SELECT app.ctx_segment() AS ctx_segment)));


--
-- Name: supplier seg_delete; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY seg_delete ON app.supplier FOR DELETE TO app_writer, app_owner, dml_admin USING ((segment_id = ( SELECT app.ctx_segment() AS ctx_segment)));


--
-- Name: supplier_material seg_delete; Type: POLICY; Schema: app; Owner: ddl_admin
--

CREATE POLICY seg_delete ON app.supplier_material FOR DELETE TO app_writer, app_owner, dml_admin USING ((segment_id = ( SELECT app.ctx_segment() AS ctx_segment)));


--
-- Name: formula seg_insert; Type: POLICY; Schema: app; Owner: ddl_admin
--

CREATE POLICY seg_insert ON app.formula FOR INSERT TO app_writer, app_owner, dml_admin WITH CHECK ((segment_id = ( SELECT app.ctx_segment() AS ctx_segment)));


--
-- Name: formula_item seg_insert; Type: POLICY; Schema: app; Owner: ddl_admin
--

CREATE POLICY seg_insert ON app.formula_item FOR INSERT TO app_writer, app_owner, dml_admin WITH CHECK ((segment_id = ( SELECT app.ctx_segment() AS ctx_segment)));


--
-- Name: production_batch seg_insert; Type: POLICY; Schema: app; Owner: ddl_admin
--

CREATE POLICY seg_insert ON app.production_batch FOR INSERT TO app_writer, app_owner, dml_admin WITH CHECK ((segment_id = ( SELECT app.ctx_segment() AS ctx_segment)));


--
-- Name: quality_certificate seg_insert; Type: POLICY; Schema: app; Owner: ddl_admin
--

CREATE POLICY seg_insert ON app.quality_certificate FOR INSERT TO app_writer, app_owner, dml_admin WITH CHECK ((segment_id = ( SELECT app.ctx_segment() AS ctx_segment)));


--
-- Name: supplier seg_insert; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY seg_insert ON app.supplier FOR INSERT TO app_writer, app_owner, dml_admin WITH CHECK ((segment_id = ( SELECT app.ctx_segment() AS ctx_segment)));


--
-- Name: supplier_material seg_insert; Type: POLICY; Schema: app; Owner: ddl_admin
--

CREATE POLICY seg_insert ON app.supplier_material FOR INSERT TO app_writer, app_owner, dml_admin WITH CHECK ((segment_id = ( SELECT app.ctx_segment() AS ctx_segment)));


--
-- Name: formula seg_select; Type: POLICY; Schema: app; Owner: ddl_admin
--

CREATE POLICY seg_select ON app.formula FOR SELECT TO app_reader, app_writer, app_owner, auditor, dml_admin USING (((CURRENT_USER = 'auditor'::name) OR (segment_id = ( SELECT app.ctx_segment() AS ctx_segment))));


--
-- Name: formula_item seg_select; Type: POLICY; Schema: app; Owner: ddl_admin
--

CREATE POLICY seg_select ON app.formula_item FOR SELECT TO app_reader, app_writer, app_owner, auditor, dml_admin USING (((CURRENT_USER = 'auditor'::name) OR (segment_id = ( SELECT app.ctx_segment() AS ctx_segment))));


--
-- Name: perf_batch seg_select; Type: POLICY; Schema: app; Owner: postgres
--

CREATE POLICY seg_select ON app.perf_batch FOR SELECT TO app_writer, app_owner USING ((segment_id = ( SELECT app.ctx_segment() AS ctx_segment)));


--
-- Name: perf_formula seg_select; Type: POLICY; Schema: app; Owner: postgres
--

CREATE POLICY seg_select ON app.perf_formula FOR SELECT TO app_writer, app_owner USING ((segment_id = ( SELECT app.ctx_segment() AS ctx_segment)));


--
-- Name: production_batch seg_select; Type: POLICY; Schema: app; Owner: ddl_admin
--

CREATE POLICY seg_select ON app.production_batch FOR SELECT TO app_reader, app_writer, app_owner, auditor, dml_admin USING (((CURRENT_USER = 'auditor'::name) OR (segment_id = ( SELECT app.ctx_segment() AS ctx_segment))));


--
-- Name: quality_certificate seg_select; Type: POLICY; Schema: app; Owner: ddl_admin
--

CREATE POLICY seg_select ON app.quality_certificate FOR SELECT TO app_reader, app_writer, app_owner, auditor, dml_admin USING (((CURRENT_USER = 'auditor'::name) OR (segment_id = ( SELECT app.ctx_segment() AS ctx_segment))));


--
-- Name: supplier seg_select; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY seg_select ON app.supplier FOR SELECT TO app_reader, app_writer, app_owner, auditor, dml_admin USING (((CURRENT_USER = 'auditor'::name) OR (segment_id = ( SELECT app.ctx_segment() AS ctx_segment))));


--
-- Name: supplier_material seg_select; Type: POLICY; Schema: app; Owner: ddl_admin
--

CREATE POLICY seg_select ON app.supplier_material FOR SELECT TO app_reader, app_writer, app_owner, auditor, dml_admin USING (((CURRENT_USER = 'auditor'::name) OR (segment_id = ( SELECT app.ctx_segment() AS ctx_segment))));


--
-- Name: formula seg_update; Type: POLICY; Schema: app; Owner: ddl_admin
--

CREATE POLICY seg_update ON app.formula FOR UPDATE TO app_writer, app_owner, dml_admin USING ((segment_id = ( SELECT app.ctx_segment() AS ctx_segment))) WITH CHECK ((segment_id = ( SELECT app.ctx_segment() AS ctx_segment)));


--
-- Name: formula_item seg_update; Type: POLICY; Schema: app; Owner: ddl_admin
--

CREATE POLICY seg_update ON app.formula_item FOR UPDATE TO app_writer, app_owner, dml_admin USING ((segment_id = ( SELECT app.ctx_segment() AS ctx_segment))) WITH CHECK ((segment_id = ( SELECT app.ctx_segment() AS ctx_segment)));


--
-- Name: production_batch seg_update; Type: POLICY; Schema: app; Owner: ddl_admin
--

CREATE POLICY seg_update ON app.production_batch FOR UPDATE TO app_writer, app_owner, dml_admin USING ((segment_id = ( SELECT app.ctx_segment() AS ctx_segment))) WITH CHECK ((segment_id = ( SELECT app.ctx_segment() AS ctx_segment)));


--
-- Name: quality_certificate seg_update; Type: POLICY; Schema: app; Owner: ddl_admin
--

CREATE POLICY seg_update ON app.quality_certificate FOR UPDATE TO app_writer, app_owner, dml_admin USING ((segment_id = ( SELECT app.ctx_segment() AS ctx_segment))) WITH CHECK ((segment_id = ( SELECT app.ctx_segment() AS ctx_segment)));


--
-- Name: supplier seg_update; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY seg_update ON app.supplier FOR UPDATE TO app_writer, app_owner, dml_admin USING ((segment_id = ( SELECT app.ctx_segment() AS ctx_segment))) WITH CHECK ((segment_id = ( SELECT app.ctx_segment() AS ctx_segment)));


--
-- Name: supplier_material seg_update; Type: POLICY; Schema: app; Owner: ddl_admin
--

CREATE POLICY seg_update ON app.supplier_material FOR UPDATE TO app_writer, app_owner, dml_admin USING ((segment_id = ( SELECT app.ctx_segment() AS ctx_segment))) WITH CHECK ((segment_id = ( SELECT app.ctx_segment() AS ctx_segment)));


--
-- Name: supplier; Type: ROW SECURITY; Schema: app; Owner: app_owner
--

ALTER TABLE app.supplier ENABLE ROW LEVEL SECURITY;

--
-- Name: supplier_material; Type: ROW SECURITY; Schema: app; Owner: ddl_admin
--

ALTER TABLE app.supplier_material ENABLE ROW LEVEL SECURITY;

--
-- Name: SCHEMA app; Type: ACL; Schema: -; Owner: ddl_admin
--

GRANT USAGE ON SCHEMA app TO app_reader;
GRANT USAGE ON SCHEMA app TO app_writer;
GRANT USAGE ON SCHEMA app TO app_owner;
GRANT USAGE ON SCHEMA app TO dml_admin;
GRANT USAGE ON SCHEMA app TO security_admin;
GRANT USAGE ON SCHEMA app TO auditor;
GRANT USAGE ON SCHEMA app TO app_report;


--
-- Name: SCHEMA audit; Type: ACL; Schema: -; Owner: security_admin
--

GRANT USAGE ON SCHEMA audit TO auditor;
GRANT USAGE ON SCHEMA audit TO ddl_admin;
GRANT USAGE ON SCHEMA audit TO app_reader;
GRANT USAGE ON SCHEMA audit TO app_writer;
GRANT USAGE ON SCHEMA audit TO app_owner;
GRANT USAGE ON SCHEMA audit TO dml_admin;


--
-- Name: SCHEMA public; Type: ACL; Schema: -; Owner: pg_database_owner
--

REVOKE USAGE ON SCHEMA public FROM PUBLIC;


--
-- Name: SCHEMA ref; Type: ACL; Schema: -; Owner: ddl_admin
--

GRANT USAGE ON SCHEMA ref TO app_reader;
GRANT USAGE ON SCHEMA ref TO app_writer;
GRANT USAGE ON SCHEMA ref TO app_owner;
GRANT USAGE ON SCHEMA ref TO dml_admin;
GRANT USAGE ON SCHEMA ref TO security_admin;


--
-- Name: SCHEMA stg; Type: ACL; Schema: -; Owner: ddl_admin
--

GRANT USAGE ON SCHEMA stg TO dml_admin;
GRANT USAGE ON SCHEMA stg TO app_owner;
GRANT USAGE ON SCHEMA stg TO security_admin;


--
-- Name: FUNCTION approve_formula(p_formula_id integer); Type: ACL; Schema: app; Owner: dml_admin
--

REVOKE ALL ON FUNCTION app.approve_formula(p_formula_id integer) FROM PUBLIC;
GRANT ALL ON FUNCTION app.approve_formula(p_formula_id integer) TO app_writer;


--
-- Name: FUNCTION ctx_segment(); Type: ACL; Schema: app; Owner: security_admin
--

REVOKE ALL ON FUNCTION app.ctx_segment() FROM PUBLIC;
GRANT ALL ON FUNCTION app.ctx_segment() TO app_reader;
GRANT ALL ON FUNCTION app.ctx_segment() TO app_writer;
GRANT ALL ON FUNCTION app.ctx_segment() TO app_owner;
GRANT ALL ON FUNCTION app.ctx_segment() TO dml_admin;
GRANT ALL ON FUNCTION app.ctx_segment() TO auditor;
GRANT ALL ON FUNCTION app.ctx_segment() TO app_report;


--
-- Name: FUNCTION log_session_start(); Type: ACL; Schema: app; Owner: security_admin
--

REVOKE ALL ON FUNCTION app.log_session_start() FROM PUBLIC;
GRANT ALL ON FUNCTION app.log_session_start() TO app_reader;
GRANT ALL ON FUNCTION app.log_session_start() TO app_writer;
GRANT ALL ON FUNCTION app.log_session_start() TO app_owner;
GRANT ALL ON FUNCTION app.log_session_start() TO auditor;


--
-- Name: FUNCTION register_batch(p_formula_id integer, p_qty_kg numeric, p_supervisor_id integer); Type: ACL; Schema: app; Owner: dml_admin
--

REVOKE ALL ON FUNCTION app.register_batch(p_formula_id integer, p_qty_kg numeric, p_supervisor_id integer) FROM PUBLIC;
GRANT ALL ON FUNCTION app.register_batch(p_formula_id integer, p_qty_kg numeric, p_supervisor_id integer) TO app_writer;


--
-- Name: FUNCTION request_temp_privilege(operation_name text, duration_min integer); Type: ACL; Schema: app; Owner: security_admin
--

REVOKE ALL ON FUNCTION app.request_temp_privilege(operation_name text, duration_min integer) FROM PUBLIC;
GRANT ALL ON FUNCTION app.request_temp_privilege(operation_name text, duration_min integer) TO app_writer;


--
-- Name: FUNCTION set_salary(p_employee_id integer, p_new_salary numeric); Type: ACL; Schema: app; Owner: dml_admin
--

REVOKE ALL ON FUNCTION app.set_salary(p_employee_id integer, p_new_salary numeric) FROM PUBLIC;
GRANT ALL ON FUNCTION app.set_salary(p_employee_id integer, p_new_salary numeric) TO app_owner;


--
-- Name: FUNCTION set_session_ctx(p_segment_id integer, p_actor_id integer); Type: ACL; Schema: app; Owner: security_admin
--

REVOKE ALL ON FUNCTION app.set_session_ctx(p_segment_id integer, p_actor_id integer) FROM PUBLIC;
GRANT ALL ON FUNCTION app.set_session_ctx(p_segment_id integer, p_actor_id integer) TO app_reader;
GRANT ALL ON FUNCTION app.set_session_ctx(p_segment_id integer, p_actor_id integer) TO app_writer;
GRANT ALL ON FUNCTION app.set_session_ctx(p_segment_id integer, p_actor_id integer) TO app_owner;
GRANT ALL ON FUNCTION app.set_session_ctx(p_segment_id integer, p_actor_id integer) TO dml_admin;
GRANT ALL ON FUNCTION app.set_session_ctx(p_segment_id integer, p_actor_id integer) TO auditor;
GRANT ALL ON FUNCTION app.set_session_ctx(p_segment_id integer, p_actor_id integer) TO app_report;


--
-- Name: FUNCTION set_supplier_bank(p_supplier_id integer, p_iban text); Type: ACL; Schema: app; Owner: postgres
--

REVOKE ALL ON FUNCTION app.set_supplier_bank(p_supplier_id integer, p_iban text) FROM PUBLIC;


--
-- Name: FUNCTION backup_audit_logs(days_interval integer); Type: ACL; Schema: audit; Owner: security_admin
--

REVOKE ALL ON FUNCTION audit.backup_audit_logs(days_interval integer) FROM PUBLIC;


--
-- Name: FUNCTION enforce_temp_privilege(); Type: ACL; Schema: audit; Owner: security_admin
--

REVOKE ALL ON FUNCTION audit.enforce_temp_privilege() FROM PUBLIC;


--
-- Name: FUNCTION fn_audit_row(); Type: ACL; Schema: audit; Owner: security_admin
--

REVOKE ALL ON FUNCTION audit.fn_audit_row() FROM PUBLIC;


--
-- Name: FUNCTION has_temp_privilege(p_operation text); Type: ACL; Schema: audit; Owner: security_admin
--

REVOKE ALL ON FUNCTION audit.has_temp_privilege(p_operation text) FROM PUBLIC;


--
-- Name: FUNCTION log_change(); Type: ACL; Schema: audit; Owner: postgres
--

REVOKE ALL ON FUNCTION audit.log_change() FROM PUBLIC;
GRANT ALL ON FUNCTION audit.log_change() TO ddl_admin;


--
-- Name: FUNCTION log_function_call(p_func character varying, p_params jsonb, p_success boolean, p_error character varying); Type: ACL; Schema: audit; Owner: security_admin
--

REVOKE ALL ON FUNCTION audit.log_function_call(p_func character varying, p_params jsonb, p_success boolean, p_error character varying) FROM PUBLIC;
GRANT ALL ON FUNCTION audit.log_function_call(p_func character varying, p_params jsonb, p_success boolean, p_error character varying) TO dml_admin;


--
-- Name: FUNCTION log_login(); Type: ACL; Schema: audit; Owner: security_admin
--

REVOKE ALL ON FUNCTION audit.log_login() FROM PUBLIC;
GRANT ALL ON FUNCTION audit.log_login() TO app_reader;
GRANT ALL ON FUNCTION audit.log_login() TO app_writer;
GRANT ALL ON FUNCTION audit.log_login() TO app_owner;
GRANT ALL ON FUNCTION audit.log_login() TO auditor;
GRANT ALL ON FUNCTION audit.log_login() TO ddl_admin;
GRANT ALL ON FUNCTION audit.log_login() TO dml_admin;


--
-- Name: FUNCTION log_row_change(); Type: ACL; Schema: audit; Owner: security_admin
--

REVOKE ALL ON FUNCTION audit.log_row_change() FROM PUBLIC;


--
-- Name: FUNCTION log_session_start(); Type: ACL; Schema: audit; Owner: security_admin
--

REVOKE ALL ON FUNCTION audit.log_session_start() FROM PUBLIC;
GRANT ALL ON FUNCTION audit.log_session_start() TO app_reader;
GRANT ALL ON FUNCTION audit.log_session_start() TO app_writer;
GRANT ALL ON FUNCTION audit.log_session_start() TO app_owner;
GRANT ALL ON FUNCTION audit.log_session_start() TO auditor;
GRANT ALL ON FUNCTION audit.log_session_start() TO ddl_admin;
GRANT ALL ON FUNCTION audit.log_session_start() TO dml_admin;


--
-- Name: FUNCTION log_user_login(); Type: ACL; Schema: audit; Owner: security_admin
--

REVOKE ALL ON FUNCTION audit.log_user_login() FROM PUBLIC;


--
-- Name: FUNCTION mask_row(p_table text, p_row jsonb); Type: ACL; Schema: audit; Owner: security_admin
--

REVOKE ALL ON FUNCTION audit.mask_row(p_table text, p_row jsonb) FROM PUBLIC;


--
-- Name: TABLE employee; Type: ACL; Schema: app; Owner: ddl_admin
--

REVOKE ALL ON TABLE app.employee FROM ddl_admin;
GRANT SELECT,UPDATE ON TABLE app.employee TO ddl_admin;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE app.employee TO app_writer;
GRANT ALL ON TABLE app.employee TO app_owner;
GRANT SELECT,INSERT,DELETE,TRUNCATE,UPDATE ON TABLE app.employee TO dml_admin;
GRANT SELECT ON TABLE app.employee TO app_reader;
GRANT SELECT ON TABLE app.employee TO auditor;


--
-- Name: COLUMN employee.employee_id; Type: ACL; Schema: app; Owner: ddl_admin
--

GRANT SELECT(employee_id),UPDATE(employee_id) ON TABLE app.employee TO ddl_admin;
GRANT SELECT(employee_id) ON TABLE app.employee TO app_reader;


--
-- Name: COLUMN employee.department; Type: ACL; Schema: app; Owner: ddl_admin
--

GRANT SELECT(department) ON TABLE app.employee TO app_reader;


--
-- Name: SEQUENCE employee_employee_id_seq; Type: ACL; Schema: app; Owner: ddl_admin
--

REVOKE ALL ON SEQUENCE app.employee_employee_id_seq FROM ddl_admin;
GRANT SELECT,USAGE ON SEQUENCE app.employee_employee_id_seq TO app_writer;
GRANT ALL ON SEQUENCE app.employee_employee_id_seq TO app_owner;
GRANT SELECT,USAGE ON SEQUENCE app.employee_employee_id_seq TO dml_admin;


--
-- Name: TABLE formula; Type: ACL; Schema: app; Owner: ddl_admin
--

REVOKE ALL ON TABLE app.formula FROM ddl_admin;
GRANT SELECT,UPDATE ON TABLE app.formula TO ddl_admin;
GRANT SELECT ON TABLE app.formula TO app_reader;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE app.formula TO app_writer;
GRANT ALL ON TABLE app.formula TO app_owner;
GRANT SELECT,INSERT,DELETE,TRUNCATE,UPDATE ON TABLE app.formula TO dml_admin;
GRANT SELECT ON TABLE app.formula TO auditor;


--
-- Name: COLUMN formula.formula_id; Type: ACL; Schema: app; Owner: ddl_admin
--

GRANT SELECT(formula_id),UPDATE(formula_id) ON TABLE app.formula TO ddl_admin;


--
-- Name: SEQUENCE formula_formula_id_seq; Type: ACL; Schema: app; Owner: ddl_admin
--

REVOKE ALL ON SEQUENCE app.formula_formula_id_seq FROM ddl_admin;
GRANT SELECT,USAGE ON SEQUENCE app.formula_formula_id_seq TO app_writer;
GRANT ALL ON SEQUENCE app.formula_formula_id_seq TO app_owner;
GRANT SELECT,USAGE ON SEQUENCE app.formula_formula_id_seq TO dml_admin;


--
-- Name: TABLE formula_item; Type: ACL; Schema: app; Owner: ddl_admin
--

REVOKE ALL ON TABLE app.formula_item FROM ddl_admin;
GRANT SELECT,UPDATE ON TABLE app.formula_item TO ddl_admin;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE app.formula_item TO app_writer;
GRANT ALL ON TABLE app.formula_item TO app_owner;
GRANT SELECT,INSERT,DELETE,TRUNCATE,UPDATE ON TABLE app.formula_item TO dml_admin;
GRANT SELECT ON TABLE app.formula_item TO app_reader;
GRANT SELECT ON TABLE app.formula_item TO auditor;


--
-- Name: TABLE fragrance; Type: ACL; Schema: app; Owner: ddl_admin
--

REVOKE ALL ON TABLE app.fragrance FROM ddl_admin;
GRANT SELECT,UPDATE ON TABLE app.fragrance TO ddl_admin;
GRANT SELECT ON TABLE app.fragrance TO app_reader;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE app.fragrance TO app_writer;
GRANT ALL ON TABLE app.fragrance TO app_owner;
GRANT SELECT,INSERT,DELETE,TRUNCATE,UPDATE ON TABLE app.fragrance TO dml_admin;


--
-- Name: SEQUENCE fragrance_fragrance_id_seq; Type: ACL; Schema: app; Owner: ddl_admin
--

REVOKE ALL ON SEQUENCE app.fragrance_fragrance_id_seq FROM ddl_admin;
GRANT SELECT,USAGE ON SEQUENCE app.fragrance_fragrance_id_seq TO app_writer;
GRANT ALL ON SEQUENCE app.fragrance_fragrance_id_seq TO app_owner;
GRANT SELECT,USAGE ON SEQUENCE app.fragrance_fragrance_id_seq TO dml_admin;


--
-- Name: TABLE perf_batch; Type: ACL; Schema: app; Owner: postgres
--

GRANT SELECT ON TABLE app.perf_batch TO app_writer;
GRANT SELECT ON TABLE app.perf_batch TO app_owner;


--
-- Name: TABLE perf_formula; Type: ACL; Schema: app; Owner: postgres
--

GRANT SELECT ON TABLE app.perf_formula TO app_writer;
GRANT SELECT ON TABLE app.perf_formula TO app_owner;


--
-- Name: TABLE production_batch; Type: ACL; Schema: app; Owner: ddl_admin
--

REVOKE ALL ON TABLE app.production_batch FROM ddl_admin;
GRANT SELECT,UPDATE ON TABLE app.production_batch TO ddl_admin;
GRANT SELECT ON TABLE app.production_batch TO app_reader;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE app.production_batch TO app_writer;
GRANT ALL ON TABLE app.production_batch TO app_owner;
GRANT SELECT,INSERT,DELETE,TRUNCATE,UPDATE ON TABLE app.production_batch TO dml_admin;
GRANT SELECT ON TABLE app.production_batch TO auditor;


--
-- Name: SEQUENCE production_batch_batch_id_seq; Type: ACL; Schema: app; Owner: ddl_admin
--

REVOKE ALL ON SEQUENCE app.production_batch_batch_id_seq FROM ddl_admin;
GRANT SELECT,USAGE ON SEQUENCE app.production_batch_batch_id_seq TO app_writer;
GRANT ALL ON SEQUENCE app.production_batch_batch_id_seq TO app_owner;
GRANT SELECT,USAGE ON SEQUENCE app.production_batch_batch_id_seq TO dml_admin;


--
-- Name: TABLE quality_certificate; Type: ACL; Schema: app; Owner: ddl_admin
--

REVOKE ALL ON TABLE app.quality_certificate FROM ddl_admin;
GRANT SELECT,UPDATE ON TABLE app.quality_certificate TO ddl_admin;
GRANT SELECT ON TABLE app.quality_certificate TO app_reader;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE app.quality_certificate TO app_writer;
GRANT ALL ON TABLE app.quality_certificate TO app_owner;
GRANT SELECT,INSERT,DELETE,TRUNCATE,UPDATE ON TABLE app.quality_certificate TO dml_admin;
GRANT SELECT ON TABLE app.quality_certificate TO auditor;


--
-- Name: SEQUENCE quality_certificate_cert_id_seq; Type: ACL; Schema: app; Owner: ddl_admin
--

REVOKE ALL ON SEQUENCE app.quality_certificate_cert_id_seq FROM ddl_admin;
GRANT SELECT,USAGE ON SEQUENCE app.quality_certificate_cert_id_seq TO app_writer;
GRANT ALL ON SEQUENCE app.quality_certificate_cert_id_seq TO app_owner;
GRANT SELECT,USAGE ON SEQUENCE app.quality_certificate_cert_id_seq TO dml_admin;


--
-- Name: TABLE raw_material; Type: ACL; Schema: app; Owner: ddl_admin
--

REVOKE ALL ON TABLE app.raw_material FROM ddl_admin;
GRANT SELECT,UPDATE ON TABLE app.raw_material TO ddl_admin;
GRANT SELECT ON TABLE app.raw_material TO app_reader;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE app.raw_material TO app_writer;
GRANT ALL ON TABLE app.raw_material TO app_owner;
GRANT SELECT,INSERT,DELETE,TRUNCATE,UPDATE ON TABLE app.raw_material TO dml_admin;


--
-- Name: SEQUENCE raw_material_material_id_seq; Type: ACL; Schema: app; Owner: ddl_admin
--

REVOKE ALL ON SEQUENCE app.raw_material_material_id_seq FROM ddl_admin;
GRANT SELECT,USAGE ON SEQUENCE app.raw_material_material_id_seq TO app_writer;
GRANT ALL ON SEQUENCE app.raw_material_material_id_seq TO app_owner;
GRANT SELECT,USAGE ON SEQUENCE app.raw_material_material_id_seq TO dml_admin;


--
-- Name: TABLE supplier; Type: ACL; Schema: app; Owner: app_owner
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE app.supplier TO app_writer;
GRANT SELECT,INSERT,DELETE,TRUNCATE,UPDATE ON TABLE app.supplier TO dml_admin;
GRANT SELECT ON TABLE app.supplier TO app_reader;
GRANT SELECT ON TABLE app.supplier TO auditor;


--
-- Name: COLUMN supplier.supplier_id; Type: ACL; Schema: app; Owner: app_owner
--

GRANT SELECT(supplier_id) ON TABLE app.supplier TO app_reader;


--
-- Name: COLUMN supplier.country_code; Type: ACL; Schema: app; Owner: app_owner
--

GRANT SELECT(country_code) ON TABLE app.supplier TO app_reader;


--
-- Name: TABLE supplier_material; Type: ACL; Schema: app; Owner: ddl_admin
--

REVOKE ALL ON TABLE app.supplier_material FROM ddl_admin;
GRANT SELECT,UPDATE ON TABLE app.supplier_material TO ddl_admin;
GRANT SELECT ON TABLE app.supplier_material TO app_reader;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE app.supplier_material TO app_writer;
GRANT ALL ON TABLE app.supplier_material TO app_owner;
GRANT SELECT,INSERT,DELETE,TRUNCATE,UPDATE ON TABLE app.supplier_material TO dml_admin;
GRANT SELECT ON TABLE app.supplier_material TO auditor;


--
-- Name: SEQUENCE supplier_supplier_id_seq; Type: ACL; Schema: app; Owner: app_owner
--

GRANT SELECT,USAGE ON SEQUENCE app.supplier_supplier_id_seq TO app_writer;
GRANT SELECT,USAGE ON SEQUENCE app.supplier_supplier_id_seq TO dml_admin;


--
-- Name: TABLE v_batch_summary; Type: ACL; Schema: app; Owner: dml_admin
--

GRANT SELECT ON TABLE app.v_batch_summary TO app_report;


--
-- Name: TABLE v_employee_work; Type: ACL; Schema: app; Owner: ddl_admin
--

GRANT SELECT ON TABLE app.v_employee_work TO app_owner;


--
-- Name: COLUMN v_employee_work.last_name; Type: ACL; Schema: app; Owner: ddl_admin
--

GRANT UPDATE(last_name) ON TABLE app.v_employee_work TO app_owner;


--
-- Name: COLUMN v_employee_work.name; Type: ACL; Schema: app; Owner: ddl_admin
--

GRANT UPDATE(name) ON TABLE app.v_employee_work TO app_owner;


--
-- Name: COLUMN v_employee_work.department; Type: ACL; Schema: app; Owner: ddl_admin
--

GRANT UPDATE(department) ON TABLE app.v_employee_work TO app_owner;


--
-- Name: TABLE v_formula_summary; Type: ACL; Schema: app; Owner: dml_admin
--

GRANT SELECT ON TABLE app.v_formula_summary TO app_report;


--
-- Name: TABLE audit_log; Type: ACL; Schema: audit; Owner: security_admin
--

REVOKE ALL ON TABLE audit.audit_log FROM security_admin;
GRANT SELECT ON TABLE audit.audit_log TO auditor;


--
-- Name: SEQUENCE audit_log_audit_id_seq; Type: ACL; Schema: audit; Owner: security_admin
--

REVOKE ALL ON SEQUENCE audit.audit_log_audit_id_seq FROM security_admin;
GRANT SELECT,USAGE ON SEQUENCE audit.audit_log_audit_id_seq TO security_admin;


--
-- Name: TABLE function_calls; Type: ACL; Schema: audit; Owner: security_admin
--

GRANT SELECT ON TABLE audit.function_calls TO auditor;


--
-- Name: TABLE login_log; Type: ACL; Schema: audit; Owner: security_admin
--

GRANT SELECT ON TABLE audit.login_log TO auditor;
GRANT INSERT ON TABLE audit.login_log TO app_writer;


--
-- Name: SEQUENCE login_log_login_id_seq; Type: ACL; Schema: audit; Owner: security_admin
--

REVOKE ALL ON SEQUENCE audit.login_log_login_id_seq FROM security_admin;
GRANT SELECT,USAGE ON SEQUENCE audit.login_log_login_id_seq TO security_admin;


--
-- Name: TABLE row_change_log; Type: ACL; Schema: audit; Owner: security_admin
--

GRANT SELECT ON TABLE audit.row_change_log TO auditor;


--
-- Name: TABLE row_change_log_archive; Type: ACL; Schema: audit; Owner: security_admin
--

GRANT SELECT ON TABLE audit.row_change_log_archive TO auditor;


--
-- Name: TABLE temp_access_log; Type: ACL; Schema: audit; Owner: security_admin
--

GRANT SELECT ON TABLE audit.temp_access_log TO auditor;


--
-- Name: TABLE temp_privilege_policy; Type: ACL; Schema: audit; Owner: security_admin
--

GRANT SELECT ON TABLE audit.temp_privilege_policy TO auditor;


--
-- Name: TABLE cert_type; Type: ACL; Schema: ref; Owner: ddl_admin
--

REVOKE ALL ON TABLE ref.cert_type FROM ddl_admin;
GRANT SELECT,UPDATE ON TABLE ref.cert_type TO ddl_admin;
GRANT SELECT ON TABLE ref.cert_type TO app_reader;
GRANT ALL ON TABLE ref.cert_type TO app_owner;
GRANT SELECT,INSERT,DELETE,TRUNCATE,UPDATE ON TABLE ref.cert_type TO dml_admin;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE ref.cert_type TO app_writer;


--
-- Name: SEQUENCE cert_type_cert_type_id_seq; Type: ACL; Schema: ref; Owner: ddl_admin
--

REVOKE ALL ON SEQUENCE ref.cert_type_cert_type_id_seq FROM ddl_admin;
GRANT ALL ON SEQUENCE ref.cert_type_cert_type_id_seq TO app_owner;
GRANT SELECT,USAGE ON SEQUENCE ref.cert_type_cert_type_id_seq TO dml_admin;
GRANT SELECT,USAGE ON SEQUENCE ref.cert_type_cert_type_id_seq TO app_writer;


--
-- Name: TABLE olfactory_family; Type: ACL; Schema: ref; Owner: ddl_admin
--

REVOKE ALL ON TABLE ref.olfactory_family FROM ddl_admin;
GRANT SELECT,UPDATE ON TABLE ref.olfactory_family TO ddl_admin;
GRANT SELECT ON TABLE ref.olfactory_family TO app_reader;
GRANT ALL ON TABLE ref.olfactory_family TO app_owner;
GRANT SELECT,INSERT,DELETE,TRUNCATE,UPDATE ON TABLE ref.olfactory_family TO dml_admin;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE ref.olfactory_family TO app_writer;


--
-- Name: SEQUENCE olfactory_family_family_id_seq; Type: ACL; Schema: ref; Owner: ddl_admin
--

REVOKE ALL ON SEQUENCE ref.olfactory_family_family_id_seq FROM ddl_admin;
GRANT ALL ON SEQUENCE ref.olfactory_family_family_id_seq TO app_owner;
GRANT SELECT,USAGE ON SEQUENCE ref.olfactory_family_family_id_seq TO dml_admin;
GRANT SELECT,USAGE ON SEQUENCE ref.olfactory_family_family_id_seq TO app_writer;


--
-- Name: TABLE role_segment; Type: ACL; Schema: ref; Owner: security_admin
--

GRANT SELECT ON TABLE ref.role_segment TO dml_admin;


--
-- Name: TABLE segment; Type: ACL; Schema: ref; Owner: ddl_admin
--

GRANT SELECT ON TABLE ref.segment TO app_reader;
GRANT SELECT ON TABLE ref.segment TO app_writer;
GRANT SELECT ON TABLE ref.segment TO app_owner;
GRANT SELECT ON TABLE ref.segment TO dml_admin;
GRANT SELECT ON TABLE ref.segment TO security_admin;


--
-- Name: TABLE unit; Type: ACL; Schema: ref; Owner: ddl_admin
--

REVOKE ALL ON TABLE ref.unit FROM ddl_admin;
GRANT SELECT,UPDATE ON TABLE ref.unit TO ddl_admin;
GRANT SELECT ON TABLE ref.unit TO app_reader;
GRANT ALL ON TABLE ref.unit TO app_owner;
GRANT SELECT,INSERT,DELETE,TRUNCATE,UPDATE ON TABLE ref.unit TO dml_admin;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE ref.unit TO app_writer;


--
-- Name: SEQUENCE unit_unit_id_seq; Type: ACL; Schema: ref; Owner: ddl_admin
--

REVOKE ALL ON SEQUENCE ref.unit_unit_id_seq FROM ddl_admin;
GRANT ALL ON SEQUENCE ref.unit_unit_id_seq TO app_owner;
GRANT SELECT,USAGE ON SEQUENCE ref.unit_unit_id_seq TO dml_admin;
GRANT SELECT,USAGE ON SEQUENCE ref.unit_unit_id_seq TO app_writer;


--
-- Name: DEFAULT PRIVILEGES FOR SEQUENCES; Type: DEFAULT ACL; Schema: app; Owner: ddl_admin
--

ALTER DEFAULT PRIVILEGES FOR ROLE ddl_admin IN SCHEMA app GRANT SELECT,USAGE ON SEQUENCES TO app_writer;
ALTER DEFAULT PRIVILEGES FOR ROLE ddl_admin IN SCHEMA app GRANT SELECT,USAGE ON SEQUENCES TO dml_admin;


--
-- Name: DEFAULT PRIVILEGES FOR TABLES; Type: DEFAULT ACL; Schema: app; Owner: ddl_admin
--

ALTER DEFAULT PRIVILEGES FOR ROLE ddl_admin IN SCHEMA app GRANT SELECT ON TABLES TO app_reader;
ALTER DEFAULT PRIVILEGES FOR ROLE ddl_admin IN SCHEMA app GRANT SELECT,INSERT,DELETE,UPDATE ON TABLES TO app_writer;
ALTER DEFAULT PRIVILEGES FOR ROLE ddl_admin IN SCHEMA app GRANT ALL ON TABLES TO app_owner;
ALTER DEFAULT PRIVILEGES FOR ROLE ddl_admin IN SCHEMA app GRANT SELECT,INSERT,DELETE,TRUNCATE,UPDATE ON TABLES TO dml_admin;


--
-- Name: DEFAULT PRIVILEGES FOR TABLES; Type: DEFAULT ACL; Schema: audit; Owner: security_admin
--

ALTER DEFAULT PRIVILEGES FOR ROLE security_admin IN SCHEMA audit GRANT SELECT ON TABLES TO auditor;


--
-- Name: DEFAULT PRIVILEGES FOR SEQUENCES; Type: DEFAULT ACL; Schema: ref; Owner: ddl_admin
--

ALTER DEFAULT PRIVILEGES FOR ROLE ddl_admin IN SCHEMA ref GRANT SELECT,USAGE ON SEQUENCES TO app_writer;
ALTER DEFAULT PRIVILEGES FOR ROLE ddl_admin IN SCHEMA ref GRANT SELECT,USAGE ON SEQUENCES TO dml_admin;


--
-- Name: DEFAULT PRIVILEGES FOR TABLES; Type: DEFAULT ACL; Schema: ref; Owner: ddl_admin
--

ALTER DEFAULT PRIVILEGES FOR ROLE ddl_admin IN SCHEMA ref GRANT SELECT ON TABLES TO app_reader;
ALTER DEFAULT PRIVILEGES FOR ROLE ddl_admin IN SCHEMA ref GRANT SELECT,INSERT,DELETE,UPDATE ON TABLES TO app_writer;
ALTER DEFAULT PRIVILEGES FOR ROLE ddl_admin IN SCHEMA ref GRANT ALL ON TABLES TO app_owner;
ALTER DEFAULT PRIVILEGES FOR ROLE ddl_admin IN SCHEMA ref GRANT SELECT,INSERT,DELETE,TRUNCATE,UPDATE ON TABLES TO dml_admin;


--
-- Name: DEFAULT PRIVILEGES FOR SEQUENCES; Type: DEFAULT ACL; Schema: stg; Owner: ddl_admin
--

ALTER DEFAULT PRIVILEGES FOR ROLE ddl_admin IN SCHEMA stg GRANT SELECT,USAGE ON SEQUENCES TO app_writer;
ALTER DEFAULT PRIVILEGES FOR ROLE ddl_admin IN SCHEMA stg GRANT SELECT,USAGE ON SEQUENCES TO dml_admin;


--
-- Name: DEFAULT PRIVILEGES FOR TABLES; Type: DEFAULT ACL; Schema: stg; Owner: ddl_admin
--

ALTER DEFAULT PRIVILEGES FOR ROLE ddl_admin IN SCHEMA stg GRANT SELECT,INSERT,DELETE,TRUNCATE,UPDATE ON TABLES TO dml_admin;


--
-- Name: DEFAULT PRIVILEGES FOR FUNCTIONS; Type: DEFAULT ACL; Schema: -; Owner: ddl_admin
--

ALTER DEFAULT PRIVILEGES FOR ROLE ddl_admin REVOKE ALL ON FUNCTIONS FROM PUBLIC;


--
-- PostgreSQL database dump complete
--

\unrestrict csXf1WpPbCxBAfKZubxjBmaQb9ITLyoDt58f5dnFPWGT0r3vYFH1xAeHbO1WcnT

