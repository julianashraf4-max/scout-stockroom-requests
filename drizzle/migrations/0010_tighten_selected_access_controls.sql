CREATE OR REPLACE FUNCTION public.has_role(_user_id uuid, _role public.app_role)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT auth.uid() IS NOT NULL
    AND _user_id = auth.uid()
    AND EXISTS (
      SELECT 1 FROM public.user_roles
      WHERE user_id = _user_id AND role = _role
    );
$$;
REVOKE ALL ON FUNCTION public.has_role(uuid, public.app_role) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.has_role(uuid, public.app_role) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.is_staff(_user_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT auth.uid() IS NOT NULL
    AND _user_id = auth.uid()
    AND EXISTS (
      SELECT 1 FROM public.user_roles
      WHERE user_id = _user_id AND role IN ('admin', 'keeper')
    );
$$;
REVOKE ALL ON FUNCTION public.is_staff(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_staff(uuid) TO authenticated, service_role;

DROP POLICY IF EXISTS "profiles read" ON public.profiles;
CREATE POLICY "profiles owner or staff read"
ON public.profiles FOR SELECT TO authenticated
USING ((SELECT auth.uid()) = id OR (SELECT public.is_staff((SELECT auth.uid()))));
REVOKE SELECT ON TABLE public.profiles FROM authenticated;
GRANT SELECT (id, full_name, created_at) ON TABLE public.profiles TO authenticated;

CREATE OR REPLACE FUNCTION public.admin_user_directory()
RETURNS TABLE(user_id uuid, full_name text, email text, created_at timestamptz)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT public.has_role(auth.uid(), 'admin'::public.app_role) THEN
    RAISE EXCEPTION 'NOT_ALLOWED';
  END IF;
  RETURN QUERY
    SELECT p.id, p.full_name, p.email, p.created_at
    FROM public.profiles p
    ORDER BY p.created_at;
END;
$$;
REVOKE ALL ON FUNCTION public.admin_user_directory() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_user_directory() TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.get_staff_user_count()
RETURNS bigint
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT CASE
    WHEN public.is_staff((SELECT auth.uid()))
      THEN (SELECT count(*) FROM public.profiles)
    ELSE 0::bigint
  END;
$$;
REVOKE ALL ON FUNCTION public.get_staff_user_count() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_staff_user_count() TO authenticated, service_role;

CREATE TABLE public.leader_contacts (
  leader_id uuid PRIMARY KEY REFERENCES public.leaders(id) ON DELETE CASCADE,
  phone text NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.leader_contacts TO authenticated;
GRANT ALL ON TABLE public.leader_contacts TO service_role;
ALTER TABLE public.leader_contacts ENABLE ROW LEVEL SECURITY;
CREATE POLICY "leader contacts staff only"
ON public.leader_contacts FOR ALL TO authenticated
USING ((SELECT public.is_staff((SELECT auth.uid()))))
WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));

INSERT INTO public.leader_contacts (leader_id, phone)
SELECT id, phone FROM public.leaders
WHERE nullif(trim(phone), '') IS NOT NULL
ON CONFLICT (leader_id) DO UPDATE SET phone = EXCLUDED.phone;
UPDATE public.leaders SET phone = NULL WHERE phone IS NOT NULL;
COMMENT ON COLUMN public.leaders.phone IS 'DEPRECATED: moved to public.leader_contacts; only staff may read contacts';

DROP POLICY IF EXISTS "leaders read" ON public.leaders;
CREATE POLICY "leaders current or staff read"
ON public.leaders FOR SELECT TO authenticated
USING (is_current OR (SELECT public.is_staff((SELECT auth.uid()))));
REVOKE SELECT ON TABLE public.leaders FROM authenticated;
GRANT SELECT (id, name, title, image_url, is_current, created_at) ON TABLE public.leaders TO authenticated;
REVOKE INSERT ON TABLE public.leaders FROM authenticated;
REVOKE UPDATE ON TABLE public.leaders FROM authenticated;
GRANT UPDATE (is_current) ON TABLE public.leaders TO authenticated;

CREATE OR REPLACE FUNCTION public.create_leader(
  _name text,
  _phone text DEFAULT NULL,
  _title text DEFAULT NULL,
  _image_url text DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE new_leader_id uuid;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'NOT_ALLOWED';
  END IF;
  IF nullif(trim(_name), '') IS NULL THEN
    RAISE EXCEPTION 'INVALID_LEADER_NAME';
  END IF;
  INSERT INTO public.leaders (name, title, image_url)
  VALUES (trim(_name), nullif(trim(_title), ''), _image_url)
  RETURNING id INTO new_leader_id;
  IF nullif(trim(_phone), '') IS NOT NULL THEN
    INSERT INTO public.leader_contacts (leader_id, phone)
    VALUES (new_leader_id, trim(_phone));
  END IF;
  RETURN new_leader_id;
END;
$$;
REVOKE ALL ON FUNCTION public.create_leader(text, text, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_leader(text, text, text, text) TO authenticated, service_role;

DROP POLICY IF EXISTS "shifts read" ON public.duty_shifts;
CREATE POLICY "shifts staff read"
ON public.duty_shifts FOR SELECT TO authenticated
USING ((SELECT public.is_staff((SELECT auth.uid()))));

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
    AND r.status IN ('pending', 'approved', 'picked_up', 'returned')
  ORDER BY r.pickup_at;
$$;
REVOKE ALL ON FUNCTION public.shared_booking_schedule() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.shared_booking_schedule() TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.booking_available(uuid, timestamptz, timestamptz, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.booking_available(uuid, timestamptz, timestamptz, uuid) TO service_role;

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
  PERFORM 1 FROM public.items WHERE id = r.item_id FOR UPDATE;
  IF _approve AND public.booking_available(
    r.item_id,
    greatest(r.pickup_at, now()),
    greatest(r.due_at, now() + interval '1 second'),
    r.id
  ) < r.quantity THEN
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

CREATE OR REPLACE FUNCTION public.decide_purchase(_order uuid, _complete boolean, _note text DEFAULT NULL)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE o public.purchase_orders; l record;
BEGIN
  SELECT * INTO o FROM public.purchase_orders WHERE id = _order FOR UPDATE;
  IF o.id IS NULL OR o.status <> 'pending' THEN RAISE EXCEPTION 'INVALID_STATUS'; END IF;
  IF _complete AND o.user_id = auth.uid() THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  IF NOT public.is_staff(auth.uid()) AND NOT (NOT _complete AND o.user_id = auth.uid()) THEN
    RAISE EXCEPTION 'NOT_ALLOWED';
  END IF;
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

DROP POLICY IF EXISTS "media read" ON storage.objects;
CREATE POLICY "public logo read"
ON storage.objects FOR SELECT TO anon
USING (bucket_id = 'media' AND (storage.foldername(name))[1] = 'logo');
CREATE POLICY "signed-in app media read"
ON storage.objects FOR SELECT TO authenticated
USING (
  bucket_id = 'media'
  AND (storage.foldername(name))[1] IN ('logo', 'items', 'products', 'leaders')
);