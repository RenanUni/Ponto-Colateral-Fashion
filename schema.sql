-- =====================================================================
--  CONTROLE DE PONTO - banco de dados (Supabase / PostgreSQL)
--  Cole tudo no Supabase > SQL Editor > New query > Run
-- =====================================================================

create extension if not exists pgcrypto with schema extensions;

-- ---------- Funcionários ----------
create table if not exists public.funcionarios (
  id                uuid primary key default gen_random_uuid(),
  nome              text not null,
  cargo             text,
  pin_hash          text,                         -- PIN guardado com hash (ninguém vê o PIN)
  jornada           int[] not null default '{0,480,480,480,480,480,240}',
                                                  -- minutos previstos: dom,seg,ter,qua,qui,sex,sáb
  almoco_min        int  not null default 60,     -- 0 = sem intervalo (só entrada/saída)
  tolerancia_min    int  not null default 10,     -- diferença até X min no dia não conta no banco
  exige_local       boolean not null default false, -- true = só bate ponto dentro do raio
  saldo_inicial_min int  not null default 0,      -- banco de horas que já existia antes do sistema
  inicio            date not null default (now() at time zone 'America/Sao_Paulo')::date,
  ativo             boolean not null default true,
  criado_em         timestamptz not null default now()
);

-- ---------- Batidas de ponto ----------
create table if not exists public.batidas (
  id             bigint generated always as identity primary key,
  funcionario_id uuid not null references public.funcionarios(id) on delete cascade,
  momento        timestamptz not null default now(),   -- hora do SERVIDOR
  tipo           text not null,                        -- entrada, saida_almoco, volta_almoco, saida
  lat            double precision,
  lng            double precision,
  distancia_m    int,
  origem         text not null default 'app',          -- app | manual
  motivo         text,                                 -- obrigatório quando manual
  aparelho       text,
  criado_em      timestamptz not null default now()
);
create index if not exists batidas_func_momento on public.batidas (funcionario_id, momento);

-- ---------- Ajustes do banco de horas (feriado, atestado, folga, etc.) ----------
create table if not exists public.ajustes (
  id             bigint generated always as identity primary key,
  funcionario_id uuid not null references public.funcionarios(id) on delete cascade,
  data           date not null,
  minutos        int  not null,        -- positivo soma, negativo desconta
  motivo         text not null,
  criado_em      timestamptz not null default now()
);

-- ---------- Configuração da empresa ----------
create table if not exists public.config (
  id      int primary key default 1 check (id = 1),
  empresa text not null default 'Minha empresa',
  lat     double precision,
  lng     double precision,
  raio_m  int not null default 150
);
insert into public.config (id) values (1) on conflict do nothing;
-- aparência (cor, logo). Pode rodar este arquivo de novo para atualizar um banco antigo.
alter table public.config add column if not exists cor text not null default '#7a1f3d';
alter table public.config add column if not exists logo text;               -- imagem em data:image/png;base64
alter table public.config add column if not exists logo_fundo boolean not null default false;

-- ---------- Tentativas de PIN erradas (proteção contra chute) ----------
create table if not exists public.falhas_pin (
  id      bigint generated always as identity primary key,
  momento timestamptz not null default now()
);

-- =====================================================================
--  SEGURANÇA: só o gestor logado lê/escreve nas tabelas.
--  Os funcionários NÃO acessam tabelas; só chamam as funções abaixo.
-- =====================================================================
alter table public.funcionarios enable row level security;
alter table public.batidas      enable row level security;
alter table public.ajustes      enable row level security;
alter table public.config       enable row level security;
alter table public.falhas_pin   enable row level security;

drop policy if exists gestor_funcionarios on public.funcionarios;
drop policy if exists gestor_batidas      on public.batidas;
drop policy if exists gestor_ajustes      on public.ajustes;
drop policy if exists gestor_config       on public.config;
create policy gestor_funcionarios on public.funcionarios for all to authenticated using (true) with check (true);
create policy gestor_batidas      on public.batidas      for all to authenticated using (true) with check (true);
create policy gestor_ajustes      on public.ajustes      for all to authenticated using (true) with check (true);
create policy gestor_config       on public.config       for all to authenticated using (true) with check (true);

-- Nome da empresa pode ser lido por todos (aparece na tela de ponto)
create or replace function public.nome_empresa()
returns text language sql security definer set search_path = public as $$
  select empresa from public.config where id = 1;
$$;

-- Nome, cor e logo (aparecem na tela de ponto para todos)
create or replace function public.visual_empresa()
returns json language sql security definer set search_path = public as $$
  select json_build_object('empresa', empresa, 'cor', cor, 'logo', logo, 'logo_fundo', logo_fundo)
    from public.config where id = 1;
$$;

-- ---------- Função interna: acha o funcionário pelo PIN ----------
create or replace function public._achar_por_pin(p_pin text)
returns public.funcionarios
language plpgsql security definer set search_path = public, extensions as $$
declare f public.funcionarios;
begin
  select * into f from public.funcionarios
   where ativo and pin_hash is not null and pin_hash = crypt(p_pin, pin_hash)
   limit 1;
  return f;  -- f.id fica null se não achou
end $$;

-- ---------- Função interna: bloqueio por excesso de PIN errado ----------
create or replace function public._bloqueado()
returns boolean language sql security definer set search_path = public as $$
  select count(*) >= 20 from public.falhas_pin where momento > now() - interval '5 minutes';
$$;

-- ---------- Status do funcionário (antes de bater) ----------
create or replace function public.status_funcionario(p_pin text)
returns json
language plpgsql security definer set search_path = public, extensions as $$
declare
  f    public.funcionarios;
  hoje date := (now() at time zone 'America/Sao_Paulo')::date;
  n    int;
  prox text;
begin
  if public._bloqueado() then
    return json_build_object('erro', 'Muitas tentativas erradas. Aguarde 5 minutos.');
  end if;
  f := public._achar_por_pin(p_pin);
  if f.id is null then
    insert into public.falhas_pin default values;
    return json_build_object('erro', 'PIN não encontrado');
  end if;

  select count(*) into n from public.batidas
   where funcionario_id = f.id and (momento at time zone 'America/Sao_Paulo')::date = hoje;

  if f.almoco_min > 0 and n < 4 then
    prox := (array['entrada','saida_almoco','volta_almoco','saida'])[n + 1];
  else
    prox := case when n % 2 = 0 then 'entrada' else 'saida' end;
  end if;

  return json_build_object(
    'nome', f.nome,
    'exige_local', f.exige_local,
    'proxima', prox,
    'agora', now(),
    'hoje', (select coalesce(json_agg(json_build_object('tipo', tipo, 'momento', momento) order by momento), '[]'::json)
               from public.batidas
              where funcionario_id = f.id and (momento at time zone 'America/Sao_Paulo')::date = hoje)
  );
end $$;

-- ---------- BATER PONTO ----------
create or replace function public.bater_ponto(
  p_pin text,
  p_lat double precision default null,
  p_lng double precision default null,
  p_aparelho text default null)
returns json
language plpgsql security definer set search_path = public, extensions as $$
declare
  f    public.funcionarios;
  c    public.config;
  hoje date := (now() at time zone 'America/Sao_Paulo')::date;
  n    int;
  ult  timestamptz;
  t    text;
  d    int;
begin
  if public._bloqueado() then
    return json_build_object('erro', 'Muitas tentativas erradas. Aguarde 5 minutos.');
  end if;
  f := public._achar_por_pin(p_pin);
  if f.id is null then
    insert into public.falhas_pin default values;
    return json_build_object('erro', 'PIN não encontrado');
  end if;

  select * into c from public.config where id = 1;

  -- distância até o local de trabalho (fórmula de Haversine)
  if p_lat is not null and p_lng is not null and c.lat is not null and c.lng is not null then
    d := round(6371000 * 2 * asin(sqrt(
           power(sin(radians(p_lat - c.lat) / 2), 2) +
           cos(radians(c.lat)) * cos(radians(p_lat)) * power(sin(radians(p_lng - c.lng) / 2), 2))));
  end if;

  if f.exige_local and c.lat is not null then
    if d is null then
      return json_build_object('erro', 'Precisa da localização. Ative o GPS e permita o acesso.');
    end if;
    if d > c.raio_m then
      return json_build_object('erro', 'Você está fora do local de trabalho (' || d || ' m de distância).');
    end if;
  end if;

  select count(*), max(momento) into n, ult from public.batidas
   where funcionario_id = f.id and (momento at time zone 'America/Sao_Paulo')::date = hoje;

  if ult is not null and now() - ult < interval '2 minutes' then
    return json_build_object('erro', 'Ponto já registrado há menos de 2 minutos.');
  end if;

  if f.almoco_min > 0 and n < 4 then
    t := (array['entrada','saida_almoco','volta_almoco','saida'])[n + 1];
  else
    t := case when n % 2 = 0 then 'entrada' else 'saida' end;
  end if;

  insert into public.batidas (funcionario_id, tipo, lat, lng, distancia_m, aparelho)
  values (f.id, t, p_lat, p_lng, d, left(p_aparelho, 150));

  return json_build_object('ok', true, 'nome', f.nome, 'tipo', t, 'momento', now(), 'batidas_hoje', n + 1);
end $$;

-- ---------- Gestor define/troca o PIN de um funcionário ----------
create or replace function public.definir_pin(p_id uuid, p_pin text)
returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  if auth.uid() is null then
    raise exception 'Sem permissão';
  end if;
  if p_pin !~ '^[0-9]{4,6}$' then
    raise exception 'O PIN deve ter de 4 a 6 números';
  end if;
  if exists (select 1 from public.funcionarios
              where id <> p_id and pin_hash is not null and pin_hash = crypt(p_pin, pin_hash)) then
    raise exception 'Esse PIN já é de outro funcionário';
  end if;
  update public.funcionarios set pin_hash = crypt(p_pin, gen_salt('bf', 8)) where id = p_id;
end $$;

-- ---------- Permissões das funções ----------
revoke all on function public._achar_por_pin(text) from public, anon, authenticated;
revoke all on function public._bloqueado()         from public, anon, authenticated;
revoke all on function public.definir_pin(uuid, text) from public, anon;
grant execute on function public.definir_pin(uuid, text) to authenticated;
grant execute on function public.status_funcionario(text) to anon, authenticated;
grant execute on function public.bater_ponto(text, double precision, double precision, text) to anon, authenticated;
grant execute on function public.nome_empresa() to anon, authenticated;
grant execute on function public.visual_empresa() to anon, authenticated;

-- ---------- Funcionário vê o próprio banco de horas ----------
create or replace function public.meu_banco(p_pin text)
returns json
language plpgsql security definer set search_path = public, extensions as $$
declare f public.funcionarios;
begin
  if public._bloqueado() then
    return json_build_object('erro', 'Muitas tentativas erradas. Aguarde 5 minutos.');
  end if;
  f := public._achar_por_pin(p_pin);
  if f.id is null then
    insert into public.falhas_pin default values;
    return json_build_object('erro', 'PIN não encontrado');
  end if;
  return json_build_object(
    'func', json_build_object('nome', f.nome, 'jornada', f.jornada, 'almoco_min', f.almoco_min,
                              'tolerancia_min', f.tolerancia_min, 'saldo_inicial_min', f.saldo_inicial_min, 'inicio', f.inicio),
    'batidas', (select coalesce(json_agg(json_build_object('momento', momento, 'origem', origem) order by momento), '[]'::json)
                  from public.batidas where funcionario_id = f.id),
    'ajustes', (select coalesce(json_agg(json_build_object('data', data, 'minutos', minutos, 'motivo', motivo) order by data), '[]'::json)
                  from public.ajustes where funcionario_id = f.id));
end $$;
grant execute on function public.meu_banco(text) to anon, authenticated;
