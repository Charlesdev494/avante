-- Integração com o Avante CRM.
--
-- O CRM aplica protocolos aqui e recebe as respostas de volta. Os dois bancos
-- continuam separados: o CRM só chama as duas funções abaixo (com um token
-- compartilhado) e este banco avisa o CRM por HTTP quando o paciente responde.
--
-- Os segredos NÃO ficam nesta migration. Depois de aplicá-la, grave:
--   insert into integracao.config values
--     ('token_sha256', encode(extensions.digest('<token>', 'sha256'), 'hex')),
--     ('crm_webhook_url', 'https://<crm>/api/public/questionario');
--   select vault.create_secret('<token>', 'crm_webhook_token');

-- 1) Paciente ligado à ficha do CRM -----------------------------------------
alter table public.patients add column if not exists crm_patient_id uuid;
create unique index if not exists patients_crm_patient_id_key
  on public.patients (crm_patient_id)
  where crm_patient_id is not null;

-- 2) Configuração privada (fora do schema exposto pela API) ------------------
create schema if not exists integracao;
revoke all on schema integracao from public, anon, authenticated;

create table if not exists integracao.config (
  chave text primary key,
  valor text not null
);
revoke all on integracao.config from public, anon, authenticated;

create or replace function integracao.checar_token(_token text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  _esperado text;
begin
  select valor into _esperado from integracao.config where chave = 'token_sha256';
  if _esperado is null
     or _token is null
     or encode(extensions.digest(_token, 'sha256'), 'hex') <> _esperado then
    raise exception 'Acesso negado.' using errcode = '42501';
  end if;
end;
$$;
revoke all on function integracao.checar_token(text) from public, anon, authenticated;

-- Tipos aceitos: os mesmos de src/lib/questionnaires.ts.
create or replace function integracao.tipos_validos()
returns text[]
language sql
immutable
set search_path = ''
as $$
  select array[
    'eva','pain_map','sf36','pcs','spadi','ndi','odi','tsk','rmdq','dn4','hads',
    'hoos','koos12','fiqr','pps','kps','nantes','peg','phq9','gad7','fabq',
    'promis_pf','promis_mobility_hip','isi','whoqol_bref','ppdi'
  ]::text[];
$$;

create or replace function integracao.avaliacoes_json(_patient_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', a.id,
           'questionnaire_type', a.questionnaire_type,
           'day', a.day,
           'scheduled_date', a.scheduled_date,
           'token', a.token,
           'responded_at', a.responded_at,
           'score', a.score
         ) order by a.day, a.questionnaire_type), '[]'::jsonb)
  from public.assessments a
  where a.patient_id = _patient_id;
$$;
revoke all on function integracao.avaliacoes_json(uuid) from public, anon, authenticated;

-- 3) O CRM aplica um protocolo -----------------------------------------------
-- Cria (ou atualiza) o paciente ligado ao CRM e agenda as avaliações que ainda
-- não existem. Reaplicar o mesmo tipo/dia não duplica nada.
create or replace function public.crm_aplicar_protocolo(
  _token text,
  _crm_patient_id uuid,
  _nome text,
  _nascimento date,
  _telefone text,
  _email text,
  _medico text,
  _medico_email text,
  _tipos text[],
  _dias integer[]
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  _pid uuid;
  _dono uuid;
  _tipo text;
  _dia integer;
begin
  perform integracao.checar_token(_token);

  if _crm_patient_id is null or coalesce(trim(_nome), '') = '' then
    raise exception 'Paciente sem identificação.';
  end if;
  if _tipos is null or cardinality(_tipos) = 0 or _dias is null or cardinality(_dias) = 0 then
    raise exception 'Escolha ao menos um questionário e um dia.';
  end if;
  if exists (select 1 from unnest(_tipos) t where t <> all (integracao.tipos_validos())) then
    raise exception 'Questionário desconhecido.';
  end if;
  if exists (select 1 from unnest(_dias) d where d < 0 or d > 365) then
    raise exception 'Dia fora do intervalo (0 a 365).';
  end if;

  select id into _pid
    from public.patients
   where crm_patient_id = _crm_patient_id and deleted_at is null;

  if _pid is null then
    -- Dono: o médico com o mesmo e-mail; senão o primeiro administrador.
    select u.id into _dono from auth.users u
     where _medico_email is not null and lower(u.email) = lower(_medico_email)
     limit 1;
    if _dono is null then
      select r.user_id into _dono from public.user_roles r
       where r.role = 'admin' order by r.created_at limit 1;
    end if;

    insert into public.patients (name, birth_date, phone, email, doctor_name, owner_id, crm_patient_id, notes)
    values (
      trim(_nome), _nascimento, nullif(trim(_telefone), ''), nullif(trim(_email), ''),
      coalesce(nullif(trim(_medico), ''), 'Médico'), _dono, _crm_patient_id,
      'Paciente enviado pelo Avante CRM.'
    )
    returning id into _pid;
  else
    update public.patients
       set name        = trim(_nome),
           birth_date  = coalesce(_nascimento, birth_date),
           phone       = coalesce(nullif(trim(_telefone), ''), phone),
           email       = coalesce(nullif(trim(_email), ''), email),
           doctor_name = coalesce(nullif(trim(_medico), ''), doctor_name)
     where id = _pid;
  end if;

  foreach _dia in array _dias loop
    foreach _tipo in array _tipos loop
      if not exists (
        select 1 from public.assessments
         where patient_id = _pid and questionnaire_type = _tipo and day = _dia
      ) then
        insert into public.assessments (patient_id, questionnaire_type, day, scheduled_date)
        values (_pid, _tipo, _dia, current_date + _dia);
      end if;
    end loop;
  end loop;

  return jsonb_build_object('patient_id', _pid, 'assessments', integracao.avaliacoes_json(_pid));
end;
$$;

-- 4) O CRM busca os resultados (usado para sincronizar) ----------------------
create or replace function public.crm_resultados(_token text, _crm_patient_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  _pid uuid;
begin
  perform integracao.checar_token(_token);
  select id into _pid
    from public.patients
   where crm_patient_id = _crm_patient_id and deleted_at is null;
  if _pid is null then
    return jsonb_build_object('patient_id', null, 'assessments', '[]'::jsonb);
  end if;
  return jsonb_build_object('patient_id', _pid, 'assessments', integracao.avaliacoes_json(_pid));
end;
$$;

revoke all on function public.crm_aplicar_protocolo(text, uuid, text, date, text, text, text, text, text[], integer[]) from public;
revoke all on function public.crm_resultados(text, uuid) from public;
grant execute on function public.crm_aplicar_protocolo(text, uuid, text, date, text, text, text, text, text[], integer[]) to anon, authenticated;
grant execute on function public.crm_resultados(text, uuid) to anon, authenticated;

-- 5) Avisa o CRM quando o paciente responde ----------------------------------
create extension if not exists pg_net with schema extensions;

create or replace function integracao.avisar_crm()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  _crm uuid;
  _url text;
  _tok text;
begin
  if new.responded_at is null then
    return new;
  end if;
  if old.responded_at is not null and new.score is not distinct from old.score then
    return new;
  end if;

  select crm_patient_id into _crm from public.patients where id = new.patient_id;
  if _crm is null then
    return new;
  end if;

  select valor into _url from integracao.config where chave = 'crm_webhook_url';
  select decrypted_secret into _tok from vault.decrypted_secrets where name = 'crm_webhook_token';
  if _url is null or _tok is null then
    return new;
  end if;

  perform net.http_post(
    url     := _url,
    body    := jsonb_build_object(
      'assessment_id', new.id,
      'crm_patient_id', _crm,
      'questionario_patient_id', new.patient_id,
      'questionnaire_type', new.questionnaire_type,
      'day', new.day,
      'scheduled_date', new.scheduled_date,
      'responded_at', new.responded_at,
      'score', new.score
    ),
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'x-integracao-token', _tok
    )
  );
  return new;
exception when others then
  -- Nunca impede o paciente de enviar a resposta; o CRM também sincroniza.
  return new;
end;
$$;
revoke all on function integracao.avisar_crm() from public, anon, authenticated;

drop trigger if exists assessments_avisar_crm on public.assessments;
create trigger assessments_avisar_crm
  after update of responded_at, score on public.assessments
  for each row execute function integracao.avisar_crm();
