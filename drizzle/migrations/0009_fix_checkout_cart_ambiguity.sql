create or replace function public.checkout_cart(_note text default null) returns uuid language plpgsql security definer set search_path=public as $$
declare oid uuid; ci record;
begin
 if auth.uid() is null then raise exception 'NOT_ALLOWED'; end if;
 perform pg_advisory_xact_lock(hashtextextended(auth.uid()::text,0));
 perform 1 from public.cart_items where user_id=auth.uid() order by product_id for update;
 if not exists(select 1 from public.cart_items where user_id=auth.uid()) then raise exception 'EMPTY_CART'; end if;
 perform 1 from public.products where id in(select product_id from public.cart_items where user_id=auth.uid()) order by id for update;
 for ci in select * from public.cart_items where user_id=auth.uid() loop
  if public.product_available(ci.product_id)<ci.quantity then raise exception 'NOT_ENOUGH_STOCK'; end if;
 end loop;
 insert into public.purchase_orders(user_id,note) values(auth.uid(),_note) returning id into oid;
 insert into public.purchase_order_lines(order_id,product_id,product_name,quantity,unit_price) select oid,p.id,p.name,x.quantity,p.price from public.cart_items x join public.products p on p.id=x.product_id where x.user_id=auth.uid();
 update public.purchase_orders set total=(select sum(quantity*unit_price) from public.purchase_order_lines where order_id=oid) where id=oid;
 delete from public.cart_items where user_id=auth.uid();
 return oid;
end $$;
revoke all on function public.checkout_cart(text) from public,anon;
grant execute on function public.checkout_cart(text) to authenticated;