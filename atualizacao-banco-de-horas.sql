-- Cole no Supabase > SQL Editor > New query > Run (só esta parte, uma vez)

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
