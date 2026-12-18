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

-- ---------- BATER PONTO ----------
drop function if exists public.bater_ponto(text, double precision, double precision, text);
create or replace function public.bater_ponto(
  p_pin text,
  p_lat double precision default null,
  p_lng double precision default null,
  p_aparelho text default null,
  p_precisao double precision default null)   -- margem de erro do GPS, em metros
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
    -- desconta a margem de erro do GPS (até 300 m), porque dentro de prédio o sinal costuma variar
    if d - least(coalesce(p_precisao, 0), 300) > c.raio_m then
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
grant execute on function public.bater_ponto(text, double precision, double precision, text, double precision) to anon, authenticated;
grant execute on function public.nome_empresa() to anon, authenticated;
grant execute on function public.visual_empresa() to anon, authenticated;

-- =====================================================================
--  VERSÃO 3: fiscal de horas, foto, afastamentos (férias/folga/atestado),
--  anexos de atestado e registro de alterações
-- =====================================================================
alter table public.funcionarios add column if not exists papel text not null default 'funcionario'; -- funcionario | fiscal
alter table public.funcionarios add column if not exists foto text;                                 -- imagem pequena (data:image/jpeg)
alter table public.ajustes add column if not exists criado_por text not null default 'gestor';
alter table public.ajustes add column if not exists criado_por_id uuid;

create table if not exists public.afastamentos (
  id             bigint generated always as identity primary key,
  funcionario_id uuid not null references public.funcionarios(id) on delete cascade,
  tipo           text not null,      -- ferias | folga | atestado | compensacao
  inicio         date not null,
  fim            date not null,
  obs            text,
  anexo          text,               -- caminho do arquivo no Storage (bucket atestados)
  anexo_nome     text,
  criado_em      timestamptz not null default now()
);
create index if not exists afastamentos_func on public.afastamentos (funcionario_id, inicio);

create table if not exists public.auditoria (
  id             bigint generated always as identity primary key,
  momento        timestamptz not null default now(),
  autor          text not null,
  autor_id       uuid,
  acao           text not null,
  funcionario_id uuid references public.funcionarios(id) on delete set null,
  detalhes       text
);

alter table public.afastamentos enable row level security;
alter table public.auditoria    enable row level security;
drop policy if exists gestor_afastamentos on public.afastamentos;
drop policy if exists gestor_auditoria    on public.auditoria;
create policy gestor_afastamentos on public.afastamentos for all to authenticated using (true) with check (true);
create policy gestor_auditoria    on public.auditoria    for all to authenticated using (true) with check (true);

-- Pasta privada para os anexos (atestados). Só o gestor logado envia e abre.
insert into storage.buckets (id, name, public) values ('atestados', 'atestados', false) on conflict (id) do nothing;
drop policy if exists atestados_gestor on storage.objects;
create policy atestados_gestor on storage.objects for all to authenticated
  using (bucket_id = 'atestados') with check (bucket_id = 'atestados');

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
    'nome', f.nome, 'foto', f.foto, 'papel', f.papel,
    'exige_local', f.exige_local,
    'proxima', prox,
    'agora', now(),
    'hoje', (select coalesce(json_agg(json_build_object('tipo', tipo, 'momento', momento) order by momento), '[]'::json)
               from public.batidas
              where funcionario_id = f.id and (momento at time zone 'America/Sao_Paulo')::date = hoje)
  );
end $$;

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
                  from public.ajustes where funcionario_id = f.id),
    'afast', (select coalesce(json_agg(json_build_object('tipo', tipo, 'inicio', inicio, 'fim', fim) order by inicio), '[]'::json)
                  from public.afastamentos where funcionario_id = f.id));
end $$;
grant execute on function public.meu_banco(text) to anon, authenticated;

-- ---------- FISCAL DE HORAS (entra com PIN) ----------
create or replace function public._fiscal(p_pin text)
returns public.funcionarios
language plpgsql security definer set search_path = public, extensions as $$
declare f public.funcionarios;
begin
  f := public._achar_por_pin(p_pin);
  if f.id is null or f.papel <> 'fiscal' then
    insert into public.falhas_pin default values;
    f := null;
  end if;
  return f;
end $$;

create or replace function public._fmt_min(m int)
returns text language sql immutable as $$
  select case when m < 0 then '-' else '+' end || (abs(m) / 60) || ':' || lpad((abs(m) % 60)::text, 2, '0');
$$;

-- Dados para o painel do fiscal: funcionários, batidas, ajustes e afastamentos do período (sem GPS)
alter table public.afastamentos add column if not exists anexo_preview text;   -- imagem reduzida do atestado, para o relatório
drop function if exists public.fiscal_dados(text, date, date, uuid);
create or replace function public.fiscal_dados(p_pin text, p_de date, p_ate date, p_func uuid default null, p_anexos boolean default false)
returns json
language plpgsql security definer set search_path = public, extensions as $$
declare
  f   public.funcionarios;
  v_ini timestamptz := (p_de::timestamp at time zone 'America/Sao_Paulo');
  v_fim timestamptz := ((p_ate + 1)::timestamp at time zone 'America/Sao_Paulo');
begin
  if public._bloqueado() then
    return json_build_object('erro', 'Muitas tentativas erradas. Aguarde 5 minutos.');
  end if;
  f := public._fiscal(p_pin);
  if f.id is null then return json_build_object('erro', 'PIN de fiscal não encontrado'); end if;
  return json_build_object(
    'eu', json_build_object('id', f.id, 'nome', f.nome, 'foto', f.foto),
    'funcs', (select coalesce(json_agg(json_build_object('id', id, 'nome', nome, 'cargo', cargo, 'foto', foto, 'jornada', jornada,
                'almoco_min', almoco_min, 'tolerancia_min', tolerancia_min, 'saldo_inicial_min', saldo_inicial_min, 'inicio', inicio) order by nome), '[]'::json)
              from public.funcionarios where ativo and (p_func is null or id = p_func)),
    'batidas', (select coalesce(json_agg(json_build_object('funcionario_id', funcionario_id, 'momento', momento, 'origem', origem) order by momento), '[]'::json)
              from public.batidas where momento >= v_ini and momento < v_fim and (p_func is null or funcionario_id = p_func)),
    'ajustes', (select coalesce(json_agg(json_build_object('id', id, 'funcionario_id', funcionario_id, 'data', data, 'minutos', minutos,
                'motivo', motivo, 'criado_por', criado_por, 'meu', criado_por_id = f.id) order by data, id), '[]'::json)
              from public.ajustes where data between p_de and p_ate and (p_func is null or funcionario_id = p_func)),
    'afast', (select coalesce(json_agg(json_build_object('funcionario_id', a.funcionario_id, 'tipo', a.tipo, 'inicio', a.inicio, 'fim', a.fim,
                'obs', a.obs, 'tem_anexo', a.anexo is not null, 'img', case when p_anexos then a.anexo_preview end) order by a.inicio), '[]'::json)
              from public.afastamentos a where a.inicio <= p_ate and a.fim >= p_de and (p_func is null or a.funcionario_id = p_func)));
end $$;

-- Fiscal adiciona ou retira horas
create or replace function public.fiscal_ajustar(p_pin text, p_func uuid, p_data date, p_minutos int, p_motivo text)
returns json
language plpgsql security definer set search_path = public, extensions as $$
declare f public.funcionarios; alvo text; novo bigint;
begin
  if public._bloqueado() then
    return json_build_object('erro', 'Muitas tentativas erradas. Aguarde 5 minutos.');
  end if;
  f := public._fiscal(p_pin);
  if f.id is null then return json_build_object('erro', 'PIN de fiscal não encontrado'); end if;
  if p_minutos is null or p_minutos = 0 or abs(p_minutos) > 24 * 60 then
    return json_build_object('erro', 'Informe uma quantidade de horas válida (até 24h).');
  end if;
  if coalesce(trim(p_motivo), '') = '' then return json_build_object('erro', 'Escreva o motivo.'); end if;
  if p_data > (now() at time zone 'America/Sao_Paulo')::date + 31 then return json_build_object('erro', 'Data muito no futuro.'); end if;
  select nome into alvo from public.funcionarios where id = p_func and ativo;
  if alvo is null then return json_build_object('erro', 'Funcionário não encontrado.'); end if;
  insert into public.ajustes (funcionario_id, data, minutos, motivo, criado_por, criado_por_id)
  values (p_func, p_data, p_minutos, left(trim(p_motivo), 200), 'Fiscal ' || f.nome, f.id)
  returning id into novo;
  insert into public.auditoria (autor, autor_id, acao, funcionario_id, detalhes)
  values ('Fiscal ' || f.nome, f.id, case when p_minutos > 0 then 'Adicionou horas' else 'Retirou horas' end, p_func,
          public._fmt_min(p_minutos) || ' em ' || to_char(p_data, 'DD/MM/YYYY') || ' · ' || left(trim(p_motivo), 200));
  return json_build_object('ok', true, 'id', novo);
end $$;

-- Fiscal desfaz um ajuste que ele mesmo fez
create or replace function public.fiscal_desfazer(p_pin text, p_ajuste bigint)
returns json
language plpgsql security definer set search_path = public, extensions as $$
declare f public.funcionarios; a public.ajustes;
begin
  if public._bloqueado() then
    return json_build_object('erro', 'Muitas tentativas erradas. Aguarde 5 minutos.');
  end if;
  f := public._fiscal(p_pin);
  if f.id is null then return json_build_object('erro', 'PIN de fiscal não encontrado'); end if;
  select * into a from public.ajustes where id = p_ajuste;
  if a.id is null or a.criado_por_id is distinct from f.id then
    return json_build_object('erro', 'Você só pode desfazer ajustes feitos por você.');
  end if;
  delete from public.ajustes where id = a.id;
  insert into public.auditoria (autor, autor_id, acao, funcionario_id, detalhes)
  values ('Fiscal ' || f.nome, f.id, 'Desfez um ajuste', a.funcionario_id,
          public._fmt_min(a.minutos) || ' em ' || to_char(a.data, 'DD/MM/YYYY') || ' · ' || a.motivo);
  return json_build_object('ok', true);
end $$;

-- PIN: fiscal precisa de 6 números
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
  if (select papel from public.funcionarios where id = p_id) = 'fiscal' and length(p_pin) < 6 then
    raise exception 'O PIN do fiscal precisa ter 6 números';
  end if;
  if exists (select 1 from public.funcionarios
              where id <> p_id and pin_hash is not null and pin_hash = crypt(p_pin, pin_hash)) then
    raise exception 'Esse PIN já é de outro funcionário';
  end if;
  update public.funcionarios set pin_hash = crypt(p_pin, gen_salt('bf', 8)) where id = p_id;
end $$;

revoke all on function public._fiscal(text) from public, anon, authenticated;
revoke all on function public.definir_pin(uuid, text) from public, anon;
grant execute on function public.definir_pin(uuid, text) to authenticated;
grant execute on function public.status_funcionario(text) to anon, authenticated;
grant execute on function public.fiscal_dados(text, date, date, uuid, boolean) to anon, authenticated;
grant execute on function public.fiscal_ajustar(text, uuid, date, int, text) to anon, authenticated;
grant execute on function public.fiscal_desfazer(text, bigint) to anon, authenticated;

-- =====================================================================
--  VERSÃO 4: feriados, pedidos de ajuste e aviso de batida esquecida
-- =====================================================================
create table if not exists public.feriados (
  data    date primary key,
  nome    text not null,
  tipo    text not null default 'feriado',   -- feriado | facultativo | emenda | empresa
  decisao text not null default 'folga'      -- folga | meio | banco | normal | pendente
);
create table if not exists public.pedidos (
  id             bigint generated always as identity primary key,
  funcionario_id uuid not null references public.funcionarios(id) on delete cascade,
  data           date not null,
  hora           time,
  tipo           text not null,              -- esqueci | autorizado | extra | outro
  descricao      text,
  status         text not null default 'pendente',  -- pendente | aprovado | recusado
  resposta       text,
  decidido_por   text,
  criado_em      timestamptz not null default now(),
  decidido_em    timestamptz
);
create index if not exists pedidos_status on public.pedidos (status, id);
alter table public.feriados enable row level security;
alter table public.pedidos  enable row level security;
drop policy if exists gestor_feriados on public.feriados;
drop policy if exists gestor_pedidos  on public.pedidos;
create policy gestor_feriados on public.feriados for all to authenticated using (true) with check (true);
create policy gestor_pedidos  on public.pedidos  for all to authenticated using (true) with check (true);

-- Status do funcionário (agora avisa batida esquecida e pedidos)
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
    'nome', f.nome, 'foto', f.foto, 'papel', f.papel,
    'exige_local', f.exige_local,
    'proxima', prox,
    'agora', now(),
    'hoje', (select coalesce(json_agg(json_build_object('tipo', tipo, 'momento', momento) order by momento), '[]'::json)
               from public.batidas
              where funcionario_id = f.id and (momento at time zone 'America/Sao_Paulo')::date = hoje),
    'esquecida', (select max(d) from (
                    select (momento at time zone 'America/Sao_Paulo')::date d from public.batidas
                     where funcionario_id = f.id and momento > now() - interval '8 days'
                       and (momento at time zone 'America/Sao_Paulo')::date < hoje
                     group by 1 having count(*) % 2 = 1) x
                   where not exists (select 1 from public.pedidos p where p.funcionario_id = f.id and p.data = x.d and p.status <> 'recusado')),
    'pedidos_abertos', (select count(*) from public.pedidos where funcionario_id = f.id and status = 'pendente')
  );
end $$;

-- Banco de horas do funcionário (com feriados e pedidos)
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
                  from public.ajustes where funcionario_id = f.id),
    'afast', (select coalesce(json_agg(json_build_object('tipo', tipo, 'inicio', inicio, 'fim', fim) order by inicio), '[]'::json)
                  from public.afastamentos where funcionario_id = f.id),
    'feriados', (select coalesce(json_agg(row_to_json(x)), '[]'::json) from public.feriados x),
    'pedidos', (select coalesce(json_agg(json_build_object('data', data, 'hora', hora, 'tipo', tipo, 'descricao', descricao, 'status', status,
                  'resposta', resposta, 'criado_em', criado_em) order by id desc), '[]'::json)
                  from (select * from public.pedidos where funcionario_id = f.id order by id desc limit 20) p));
end $$;

-- Funcionário pede um ajuste
create or replace function public.pedir_ajuste(p_pin text, p_data date, p_hora time, p_tipo text, p_desc text)
returns json
language plpgsql security definer set search_path = public, extensions as $$
declare f public.funcionarios; hoje date := (now() at time zone 'America/Sao_Paulo')::date;
begin
  if public._bloqueado() then
    return json_build_object('erro', 'Muitas tentativas erradas. Aguarde 5 minutos.');
  end if;
  f := public._achar_por_pin(p_pin);
  if f.id is null then
    insert into public.falhas_pin default values;
    return json_build_object('erro', 'PIN não encontrado');
  end if;
  if p_tipo not in ('esqueci', 'autorizado', 'extra', 'outro') then return json_build_object('erro', 'Escolha o que aconteceu.'); end if;
  if p_data is null or p_data > hoje or p_data < hoje - 60 then return json_build_object('erro', 'Escolha um dia dos últimos 60 dias.'); end if;
  if p_tipo = 'esqueci' and p_hora is null then return json_build_object('erro', 'Informe o horário que você esqueceu de bater.'); end if;
  if (select count(*) from public.pedidos where funcionario_id = f.id and status = 'pendente') >= 10 then
    return json_build_object('erro', 'Você já tem 10 pedidos esperando resposta.');
  end if;
  insert into public.pedidos (funcionario_id, data, hora, tipo, descricao) values (f.id, p_data, p_hora, p_tipo, nullif(left(trim(coalesce(p_desc, '')), 300), ''));
  return json_build_object('ok', true);
end $$;

-- Painel do fiscal (agora com feriados e pedidos pendentes)
create or replace function public.fiscal_dados(p_pin text, p_de date, p_ate date, p_func uuid default null, p_anexos boolean default false)
returns json
language plpgsql security definer set search_path = public, extensions as $$
declare
  f   public.funcionarios;
  v_ini timestamptz := (p_de::timestamp at time zone 'America/Sao_Paulo');
  v_fim timestamptz := ((p_ate + 1)::timestamp at time zone 'America/Sao_Paulo');
begin
  if public._bloqueado() then
    return json_build_object('erro', 'Muitas tentativas erradas. Aguarde 5 minutos.');
  end if;
  f := public._fiscal(p_pin);
  if f.id is null then return json_build_object('erro', 'PIN de fiscal não encontrado'); end if;
  return json_build_object(
    'eu', json_build_object('id', f.id, 'nome', f.nome, 'foto', f.foto),
    'funcs', (select coalesce(json_agg(json_build_object('id', id, 'nome', nome, 'cargo', cargo, 'foto', foto, 'jornada', jornada,
                'almoco_min', almoco_min, 'tolerancia_min', tolerancia_min, 'saldo_inicial_min', saldo_inicial_min, 'inicio', inicio) order by nome), '[]'::json)
              from public.funcionarios where ativo and (p_func is null or id = p_func)),
    'batidas', (select coalesce(json_agg(json_build_object('funcionario_id', funcionario_id, 'momento', momento, 'origem', origem) order by momento), '[]'::json)
              from public.batidas where momento >= v_ini and momento < v_fim and (p_func is null or funcionario_id = p_func)),
    'ajustes', (select coalesce(json_agg(json_build_object('id', id, 'funcionario_id', funcionario_id, 'data', data, 'minutos', minutos,
                'motivo', motivo, 'criado_por', criado_por, 'meu', criado_por_id = f.id) order by data, id), '[]'::json)
              from public.ajustes where data between p_de and p_ate and (p_func is null or funcionario_id = p_func)),
    'afast', (select coalesce(json_agg(json_build_object('funcionario_id', a.funcionario_id, 'tipo', a.tipo, 'inicio', a.inicio, 'fim', a.fim,
                'obs', a.obs, 'tem_anexo', a.anexo is not null, 'img', case when p_anexos then a.anexo_preview end) order by a.inicio), '[]'::json)
              from public.afastamentos a where a.inicio <= p_ate and a.fim >= p_de and (p_func is null or a.funcionario_id = p_func)),
    'feriados', (select coalesce(json_agg(row_to_json(x)), '[]'::json) from public.feriados x),
    'pedidos', (select coalesce(json_agg(json_build_object('id', p.id, 'funcionario_id', p.funcionario_id, 'data', p.data, 'hora', p.hora,
                'tipo', p.tipo, 'descricao', p.descricao, 'criado_em', p.criado_em) order by p.id), '[]'::json)
              from public.pedidos p join public.funcionarios u on u.id = p.funcionario_id
             where p.status = 'pendente' and u.ativo));
end $$;

-- Fiscal aprova ou recusa um pedido
create or replace function public.fiscal_decidir(p_pin text, p_id bigint, p_aprovar boolean, p_minutos int default null, p_hora time default null, p_resposta text default null)
returns json
language plpgsql security definer set search_path = public, extensions as $$
declare f public.funcionarios; p public.pedidos; quem text;
begin
  if public._bloqueado() then
    return json_build_object('erro', 'Muitas tentativas erradas. Aguarde 5 minutos.');
  end if;
  f := public._fiscal(p_pin);
  if f.id is null then return json_build_object('erro', 'PIN de fiscal não encontrado'); end if;
  select * into p from public.pedidos where id = p_id and status = 'pendente';
  if p.id is null then return json_build_object('erro', 'Esse pedido já foi respondido.'); end if;
  quem := 'Fiscal ' || f.nome;
  if p_aprovar then
    if p_hora is not null then
      insert into public.batidas (funcionario_id, momento, tipo, origem, motivo)
      values (p.funcionario_id, (p.data + p_hora)::timestamp at time zone 'America/Sao_Paulo', 'manual', 'manual', 'Pedido aprovado por ' || quem);
    elsif coalesce(p_minutos, 0) <> 0 and abs(p_minutos) <= 24 * 60 then
      insert into public.ajustes (funcionario_id, data, minutos, motivo, criado_por, criado_por_id)
      values (p.funcionario_id, p.data, p_minutos, left('Pedido: ' || coalesce(p.descricao, p.tipo), 200), quem, f.id);
    else
      return json_build_object('erro', 'Informe o horário ou as horas.');
    end if;
  end if;
  update public.pedidos set status = case when p_aprovar then 'aprovado' else 'recusado' end,
         resposta = nullif(left(trim(coalesce(p_resposta, '')), 200), ''), decidido_por = quem, decidido_em = now()
   where id = p.id;
  insert into public.auditoria (autor, autor_id, acao, funcionario_id, detalhes)
  values (quem, f.id, case when p_aprovar then 'Aprovou pedido' else 'Recusou pedido' end, p.funcionario_id,
          to_char(p.data, 'DD/MM/YYYY') || coalesce(' · batida ' || to_char(p_hora, 'HH24:MI'), '')
          || case when p_minutos is not null and p_aprovar and p_hora is null then ' · ' || public._fmt_min(p_minutos) else '' end
          || ' · ' || coalesce(p.descricao, ''));
  return json_build_object('ok', true);
end $$;

grant execute on function public.status_funcionario(text) to anon, authenticated;
grant execute on function public.meu_banco(text) to anon, authenticated;
grant execute on function public.pedir_ajuste(text, date, time, text, text) to anon, authenticated;
grant execute on function public.fiscal_dados(text, date, date, uuid, boolean) to anon, authenticated;
grant execute on function public.fiscal_decidir(text, bigint, boolean, int, time, text) to anon, authenticated;

-- ---------- Funcionário troca a própria foto ----------
create or replace function public.minha_foto(p_pin text, p_foto text)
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
  if p_foto is not null and (p_foto not like 'data:image/jpeg;base64,%' or length(p_foto) > 300000) then
    return json_build_object('erro', 'Foto inválida ou muito grande.');
  end if;
  update public.funcionarios set foto = p_foto where id = f.id;
  return json_build_object('ok', true);
end $$;
grant execute on function public.minha_foto(text, text) to anon, authenticated;
