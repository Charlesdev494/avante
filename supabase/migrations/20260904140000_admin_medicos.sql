-- =============================================================================
-- Painel do administrador: quais médicos usam o Avante Questionários
-- =============================================================================
-- O app já tinha a tabela user_roles e a função has_role(), mas ninguém era
-- admin e nada consultava isso. Esta migration fecha o circuito:
--
--   1. o Dr. Charles vira admin;
--   2. uma função devolve a lista de médicos cadastrados, com quantos
--      pacientes e avaliações cada um tem.
--
-- O que a função NÃO devolve: nome, telefone ou qualquer resposta de paciente
-- de outro médico. Administrar a plataforma é saber quem a usa e o quanto —
-- não é abrir o prontuário alheio. Se um dia isso for necessário, que seja uma
-- decisão explícita, com outra função e outro nome.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- 1. O Dr. Charles como admin
-- ---------------------------------------------------------------------------
-- Por e-mail, e não por UUID chumbado: assim a migration continua legível e
-- funciona em qualquer ambiente onde essa conta exista.
--
-- user_roles tem RLS com política só de SELECT da própria linha: ninguém vira
-- admin pelo app, nem por engano nem de propósito. Papel novo entra por SQL.
insert into public.user_roles (user_id, role)
select u.id, 'admin'::public.app_role
from auth.users u
where u.email = 'charles@singular.med.br'
on conflict (user_id, role) do nothing;

-- ---------------------------------------------------------------------------
-- 2. A lista de médicos
-- ---------------------------------------------------------------------------
-- SECURITY DEFINER porque auth.users é invisível para o app; a checagem de
-- admin acontece na primeira linha, antes de qualquer leitura.
--
-- Os pacientes na lixeira (deleted_at) entram numa coluna separada em vez de
-- somarem no total: foi exatamente essa mistura que fez a home mostrar 3
-- pacientes com 1 na lista.
create or replace function public.admin_medicos()
returns table (
  user_id uuid,
  email text,
  criado_em timestamptz,
  ultimo_acesso timestamptz,
  pacientes bigint,
  pacientes_na_lixeira bigint,
  avaliacoes bigint,
  avaliacoes_respondidas bigint,
  ultima_atividade timestamptz,
  eh_admin boolean
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.has_role((select auth.uid()), 'admin') then
    raise exception 'acesso restrito ao administrador';
  end if;

  return query
  select
    u.id,
    u.email::text,
    u.created_at,
    u.last_sign_in_at,
    count(distinct p.id) filter (where p.deleted_at is null),
    count(distinct p.id) filter (where p.deleted_at is not null),
    -- Mesma régua dos pacientes: o que está na lixeira não soma. Contar
    -- paciente ativo e avaliação de paciente apagado na mesma tela foi o que
    -- deixou a home dizendo 3 com 1 no lugar.
    count(a.id) filter (where p.deleted_at is null),
    count(a.id) filter (where p.deleted_at is null and a.responded_at is not null),
    max(a.responded_at) filter (where p.deleted_at is null),
    public.has_role(u.id, 'admin')
  from auth.users u
  left join public.patients p on p.owner_id = u.id
  left join public.assessments a on a.patient_id = p.id
  group by u.id, u.email, u.created_at, u.last_sign_in_at
  order by u.created_at;
end;
$$;

-- A Supabase mantém um ALTER DEFAULT PRIVILEGES dando EXECUTE ao anon em toda
-- função nova do schema public. `revoke ... from public` não desfaz isso — o
-- anon precisa ser citado pelo nome, senão a função fica alcançável sem login.
revoke all on function public.admin_medicos() from public;
revoke all on function public.admin_medicos() from anon;
grant execute on function public.admin_medicos() to authenticated;
