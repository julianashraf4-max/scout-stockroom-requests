ALTER TABLE public.requests
  ADD COLUMN pickup_shift_id uuid,
  ADD COLUMN return_shift_id uuid;
ALTER TABLE public.requests
  ADD CONSTRAINT requests_pickup_shift_id_fkey FOREIGN KEY (pickup_shift_id) REFERENCES public.duty_shifts(id),
  ADD CONSTRAINT requests_return_shift_id_fkey FOREIGN KEY (return_shift_id) REFERENCES public.duty_shifts(id);
CREATE INDEX requests_pickup_shift_id_idx ON public.requests(pickup_shift_id);
CREATE INDEX requests_return_shift_id_idx ON public.requests(return_shift_id);

ALTER TABLE public.purchase_orders
  ADD COLUMN collection_at timestamptz,
  ADD COLUMN collection_shift_id uuid;
ALTER TABLE public.purchase_orders
  ADD CONSTRAINT purchase_orders_collection_shift_id_fkey FOREIGN KEY (collection_shift_id) REFERENCES public.duty_shifts(id);
CREATE INDEX purchase_orders_collection_shift_id_idx ON public.purchase_orders(collection_shift_id);

CREATE OR REPLACE FUNCTION public.check_request_stock()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_available integer;
BEGIN
  IF TG_OP = 'UPDATE'
    AND new.item_id IS NOT DISTINCT FROM old.item_id
    AND new.quantity IS NOT DISTINCT FROM old.quantity
    AND new.pickup_at IS NOT DISTINCT FROM old.pickup_at
    AND new.due_at IS NOT DISTINCT FROM old.due_at
    AND new.pickup_shift_id IS NOT DISTINCT FROM old.pickup_shift_id
    AND new.return_shift_id IS NOT DISTINCT FROM old.return_shift_id THEN
    RETURN new;
  END IF;

  IF new.quantity IS NULL OR new.quantity <= 0 THEN
    RAISE EXCEPTION 'INVALID_REQUEST_QUANTITY';
  END IF;

  IF new.source = 'external' THEN
    IF NOT public.is_staff(auth.uid()) OR new.status <> 'picked_up' THEN
      RAISE EXCEPTION 'NOT_ALLOWED';
    END IF;
    SELECT quantity INTO v_available FROM public.items WHERE id = new.item_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'ITEM_NOT_FOUND'; END IF;
    IF v_available < new.quantity THEN RAISE EXCEPTION 'NOT_ENOUGH_STOCK'; END IF;
    RETURN new;
  END IF;

  IF new.source <> 'website' THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  IF new.status = 'pending' AND new.pickup_at IS NULL AND new.due_at IS NULL THEN
    RETURN new;
  END IF;
  IF new.status NOT IN ('pending', 'approved') THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  IF new.pickup_at IS NULL OR new.due_at IS NULL OR new.due_at <= new.pickup_at THEN
    RAISE EXCEPTION 'INVALID_DATES';
  END IF;
  IF new.pickup_at < now() + interval '24 hours' THEN RAISE EXCEPTION 'ADVANCE_24_HOURS'; END IF;
  IF new.status = 'approved' AND (new.pickup_shift_id IS NULL OR new.return_shift_id IS NULL) THEN
    RAISE EXCEPTION 'APPOINTMENT_REQUIRED';
  END IF;

  PERFORM 1 FROM public.items WHERE id = new.item_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'ITEM_NOT_FOUND'; END IF;
  IF public.booking_available(new.item_id, new.pickup_at, new.due_at, new.id) < new.quantity THEN
    RAISE EXCEPTION 'NOT_ENOUGH_STOCK';
  END IF;
  RETURN new;
END;
$$;

CREATE OR REPLACE FUNCTION public.decide_request(_request_id uuid, _approve boolean)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE r public.requests;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  SELECT * INTO r FROM public.requests WHERE id = _request_id FOR UPDATE;
  IF r.id IS NULL OR r.status <> 'pending' THEN RAISE EXCEPTION 'INVALID_STATUS'; END IF;
  IF r.user_id = auth.uid() THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  IF _approve AND (r.pickup_at IS NULL OR r.due_at IS NULL OR r.pickup_shift_id IS NULL OR r.return_shift_id IS NULL) THEN
    RAISE EXCEPTION 'APPOINTMENT_REQUIRED';
  END IF;
  IF _approve AND r.pickup_at < now() + interval '24 hours' THEN RAISE EXCEPTION 'ADVANCE_24_HOURS'; END IF;
  PERFORM 1 FROM public.items WHERE id = r.item_id FOR UPDATE;
  IF _approve AND public.booking_available(r.item_id, r.pickup_at, r.due_at, r.id) < r.quantity THEN
    RAISE EXCEPTION 'NOT_ENOUGH_STOCK';
  END IF;
  UPDATE public.requests
  SET status = CASE WHEN _approve THEN 'approved' ELSE 'rejected' END,
      decided_by = auth.uid(), decided_at = now()
  WHERE id = r.id;
END;
$$;
REVOKE ALL ON FUNCTION public.decide_request(uuid, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.decide_request(uuid, boolean) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.schedule_request(_request_id uuid, _pickup_shift uuid, _return_shift uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  r public.requests;
  ps public.duty_shifts;
  rs public.duty_shifts;
  v_pickup timestamptz;
  v_return timestamptz;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  SELECT * INTO r FROM public.requests WHERE id = _request_id FOR UPDATE;
  IF r.id IS NULL OR r.status <> 'pending' THEN RAISE EXCEPTION 'INVALID_STATUS'; END IF;
  IF r.user_id = auth.uid() THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  SELECT * INTO ps FROM public.duty_shifts WHERE id = _pickup_shift FOR SHARE;
  SELECT * INTO rs FROM public.duty_shifts WHERE id = _return_shift FOR SHARE;
  IF ps.id IS NULL OR rs.id IS NULL OR ps.start_time IS NULL OR ps.end_time IS NULL OR rs.start_time IS NULL OR rs.end_time IS NULL
    OR ps.end_time <= ps.start_time OR rs.end_time <= rs.start_time THEN
    RAISE EXCEPTION 'APPOINTMENT_REQUIRED';
  END IF;
  v_pickup := (ps.duty_date + ps.start_time) AT TIME ZONE 'Africa/Cairo';
  v_return := (rs.duty_date + rs.start_time) AT TIME ZONE 'Africa/Cairo';
  IF v_pickup < now() + interval '24 hours' THEN RAISE EXCEPTION 'ADVANCE_24_HOURS'; END IF;
  IF v_return <= v_pickup THEN RAISE EXCEPTION 'INVALID_DATES'; END IF;
  PERFORM 1 FROM public.items WHERE id = r.item_id FOR UPDATE;
  IF public.booking_available(r.item_id, v_pickup, v_return, r.id) < r.quantity THEN
    RAISE EXCEPTION 'NOT_ENOUGH_STOCK';
  END IF;
  UPDATE public.requests
  SET pickup_at = v_pickup,
      due_at = v_return,
      pickup_date = ps.duty_date,
      return_date = rs.duty_date,
      pickup_shift_id = ps.id,
      return_shift_id = rs.id,
      status = 'approved',
      decided_by = auth.uid(),
      decided_at = now()
  WHERE id = r.id;
  INSERT INTO public.reservation_events(request_id, action, note)
  VALUES (r.id, 'appointment_assigned', 'Pickup and return appointments assigned from the Leaders schedule');
END;
$$;
REVOKE ALL ON FUNCTION public.schedule_request(uuid, uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.schedule_request(uuid, uuid, uuid) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.shared_booking_schedule()
RETURNS TABLE(id uuid, item_name text, quantity integer, pickup_at timestamptz, due_at timestamptz, status text, source text)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT r.id, i.name, r.quantity, r.pickup_at, r.due_at, r.status, r.source
  FROM public.requests r
  JOIN public.items i ON i.id = r.item_id
  WHERE auth.uid() IS NOT NULL
    AND public.is_staff(auth.uid())
    AND r.pickup_at IS NOT NULL
    AND r.status IN ('pending', 'approved', 'picked_up', 'returned')
  ORDER BY r.pickup_at;
$$;
REVOKE ALL ON FUNCTION public.shared_booking_schedule() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.shared_booking_schedule() TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.guard_store_friday()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF extract(isodow FROM now() AT TIME ZONE 'Africa/Cairo') = 5 THEN
    IF TG_OP = 'INSERT' THEN RAISE EXCEPTION 'STORE_FRIDAY_CLOSED'; END IF;
    IF new.status = 'completed' AND old.status IS DISTINCT FROM new.status THEN
      RAISE EXCEPTION 'STORE_FRIDAY_CLOSED';
    END IF;
  END IF;
  IF new.collection_at IS NOT NULL
    AND extract(isodow FROM new.collection_at AT TIME ZONE 'Africa/Cairo') = 5 THEN
    RAISE EXCEPTION 'STORE_FRIDAY_CLOSED';
  END IF;
  RETURN new;
END;
$$;

CREATE OR REPLACE FUNCTION public.schedule_purchase_collection(_order uuid, _shift uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  o public.purchase_orders;
  s public.duty_shifts;
  v_collection timestamptz;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  SELECT * INTO o FROM public.purchase_orders WHERE id = _order FOR UPDATE;
  IF o.id IS NULL OR o.status <> 'pending' THEN RAISE EXCEPTION 'INVALID_STATUS'; END IF;
  IF o.user_id = auth.uid() THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  SELECT * INTO s FROM public.duty_shifts WHERE id = _shift FOR SHARE;
  IF s.id IS NULL OR s.start_time IS NULL OR s.end_time IS NULL OR s.end_time <= s.start_time THEN
    RAISE EXCEPTION 'APPOINTMENT_REQUIRED';
  END IF;
  v_collection := (s.duty_date + s.start_time) AT TIME ZONE 'Africa/Cairo';
  IF v_collection <= now() THEN RAISE EXCEPTION 'APPOINTMENT_IN_PAST'; END IF;
  IF extract(isodow FROM v_collection AT TIME ZONE 'Africa/Cairo') = 5 THEN
    RAISE EXCEPTION 'STORE_FRIDAY_CLOSED';
  END IF;
  UPDATE public.purchase_orders
  SET status = 'scheduled', collection_at = v_collection, collection_shift_id = s.id,
      decided_by = auth.uid(), decided_at = now()
  WHERE id = o.id;
END;
$$;
REVOKE ALL ON FUNCTION public.schedule_purchase_collection(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.schedule_purchase_collection(uuid, uuid) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.decide_purchase(_order uuid, _complete boolean, _note text DEFAULT NULL)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE o public.purchase_orders; l record;
BEGIN
  SELECT * INTO o FROM public.purchase_orders WHERE id = _order FOR UPDATE;
  IF o.id IS NULL OR o.status NOT IN ('pending', 'scheduled') THEN RAISE EXCEPTION 'INVALID_STATUS'; END IF;
  IF _complete AND o.user_id = auth.uid() THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  IF NOT public.is_staff(auth.uid()) AND NOT (NOT _complete AND o.user_id = auth.uid()) THEN
    RAISE EXCEPTION 'NOT_ALLOWED';
  END IF;
  IF _complete AND (o.status <> 'scheduled' OR o.collection_at IS NULL) THEN RAISE EXCEPTION 'APPOINTMENT_REQUIRED'; END IF;
  IF _complete AND o.collection_at > now() THEN RAISE EXCEPTION 'APPOINTMENT_NOT_DUE'; END IF;
  PERFORM 1 FROM public.products
   WHERE id IN (SELECT product_id FROM public.purchase_order_lines WHERE order_id = o.id)
   ORDER BY id FOR UPDATE;
  UPDATE public.purchase_orders
  SET status = CASE WHEN _complete THEN 'completed' ELSE 'cancelled' END,
      decided_by = auth.uid(), decided_at = now(), note = coalesce(_note, note)
  WHERE id = o.id;
  IF _complete THEN
    FOR l IN SELECT * FROM public.purchase_order_lines WHERE order_id = o.id LOOP
      UPDATE public.products SET stock = stock - l.quantity
      WHERE id = l.product_id AND stock >= l.quantity;
      IF NOT FOUND THEN RAISE EXCEPTION 'NOT_ENOUGH_STOCK'; END IF;
    END LOOP;
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.decide_purchase(uuid, boolean, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.decide_purchase(uuid, boolean, text) TO authenticated, service_role;