-- TEND: run once in Supabase > SQL Editor.
create table if not exists admins (user_id uuid primary key references auth.users on delete cascade);

create table if not exists products (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  department text not null check (department in
    ('Personal Care','Kitchen & Sink Utility','Home & Living','Desk & Paper','Soft Apparel & Carry')),
  description text default '',
  price integer not null check (price >= 0),      -- naira
  image_url text,
  in_stock boolean not null default true,
  active boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists orders (
  id uuid primary key default gen_random_uuid(),
  ref text not null unique,
  customer_name text not null,
  phone text not null,
  address text not null,
  note text default '',
  items jsonb not null,                            -- [{id,name,price,qty}] snapshot taken server-side
  total integer not null,
  status text not null default 'new'
    check (status in ('new','confirmed','out_for_delivery','delivered','cancelled')),
  created_at timestamptz not null default now()
);

alter table admins   enable row level security;
alter table products enable row level security;
alter table orders   enable row level security;

create or replace function is_admin() returns boolean
language sql security definer set search_path = public stable
as $$ select exists (select 1 from admins where user_id = auth.uid()) $$;

-- Public can only read active products. Admins manage everything.
create policy "public reads active products" on products for select using (active = true or is_admin());
create policy "admin writes products" on products for all using (is_admin()) with check (is_admin());
-- Orders: nobody inserts directly; only admins read/update. Customers use place_order().
create policy "admin reads orders"   on orders for select using (is_admin());
create policy "admin updates orders" on orders for update using (is_admin()) with check (is_admin());
create policy "admin reads admins"   on admins for select using (user_id = auth.uid());

-- Prices are recomputed from the products table, so the browser can never set its own price.
create or replace function place_order(p_name text, p_phone text, p_address text, p_note text, p_items jsonb)
returns text language plpgsql security definer set search_path = public as $$
declare it jsonb; prod products; qty int; lines jsonb := '[]'; tot int := 0; r text;
begin
  if length(trim(p_name)) < 2 or length(trim(p_phone)) < 7 or length(trim(p_address)) < 5 then
    raise exception 'Please fill in name, phone and delivery address';
  end if;
  if jsonb_array_length(p_items) = 0 or jsonb_array_length(p_items) > 50 then
    raise exception 'Cart is empty or too large';
  end if;
  for it in select * from jsonb_array_elements(p_items) loop
    qty := (it->>'qty')::int;
    select * into prod from products where id = (it->>'id')::uuid and active and in_stock;
    if not found or qty < 1 or qty > 99 then raise exception 'An item is unavailable'; end if;
    lines := lines || jsonb_build_object('id',prod.id,'name',prod.name,'price',prod.price,'qty',qty);
    tot := tot + prod.price * qty;
  end loop;
  r := 'TND-' || upper(substr(md5(random()::text), 1, 6));
  insert into orders(ref, customer_name, phone, address, note, items, total)
  values (r, trim(p_name), trim(p_phone), trim(p_address), left(coalesce(p_note,''), 500), lines, tot);
  return r;
end $$;
grant execute on function place_order(text,text,text,text,jsonb) to anon, authenticated;

-- After you create your admin login (Authentication > Users), run:
-- insert into admins(user_id) select id from auth.users where email = 'YOUR_EMAIL';
