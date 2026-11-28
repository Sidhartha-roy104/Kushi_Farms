-- ============================================================================
-- Abuse Protection: Rate Limiting + Stale Pending Order Expiration + Refund Flag
-- ============================================================================

-- 1. Rate-limit counter table (no public access; service_role / SECURITY DEFINER only)
CREATE TABLE IF NOT EXISTS public.rate_limit_counters (
  bucket_key TEXT PRIMARY KEY,
  hits INTEGER NOT NULL DEFAULT 1,
  expires_at TIMESTAMPTZ NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_rate_limit_expires_at
  ON public.rate_limit_counters (expires_at);

ALTER TABLE public.rate_limit_counters ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.rate_limit_counters FROM PUBLIC, anon, authenticated;
GRANT ALL ON TABLE public.rate_limit_counters TO service_role;

-- 2. Check if a key is currently over limit WITHOUT incrementing
CREATE OR REPLACE FUNCTION public.is_rate_limited(
  p_key TEXT,
  p_limit INTEGER
)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_row public.rate_limit_counters%ROWTYPE;
BEGIN
  SELECT * INTO v_row
  FROM public.rate_limit_counters
  WHERE bucket_key = p_key;

  IF NOT FOUND OR v_row.expires_at <= now() THEN
    RETURN false;
  END IF;

  RETURN v_row.hits >= p_limit;
END;
$$;

REVOKE ALL ON FUNCTION public.is_rate_limited(TEXT, INTEGER) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.is_rate_limited(TEXT, INTEGER) TO service_role;

-- 3. Atomically increment & check rate limit (returns true if allowed, false if blocked)
CREATE OR REPLACE FUNCTION public.check_rate_limit(
  p_key TEXT,
  p_limit INTEGER,
  p_window_seconds INTEGER
)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_hits INTEGER;
  v_exp TIMESTAMPTZ := now() + make_interval(secs => p_window_seconds);
BEGIN
  INSERT INTO public.rate_limit_counters (bucket_key, hits, expires_at)
  VALUES (p_key, 1, v_exp)
  ON CONFLICT (bucket_key) DO UPDATE
  SET
    hits = CASE
      WHEN public.rate_limit_counters.expires_at <= now() THEN 1
      ELSE public.rate_limit_counters.hits + 1
    END,
    expires_at = CASE
      WHEN public.rate_limit_counters.expires_at <= now() THEN v_exp
      ELSE public.rate_limit_counters.expires_at
    END
  RETURNING hits INTO v_hits;

  RETURN v_hits <= p_limit;
END;
$$;

REVOKE ALL ON FUNCTION public.check_rate_limit(TEXT, INTEGER, INTEGER) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.check_rate_limit(TEXT, INTEGER, INTEGER) TO service_role;

-- 4. Rate-limit direct client inserts on custom_packages (30/hr per IP, 5/hr per phone)
CREATE OR REPLACE FUNCTION public.enforce_custom_package_rate_limit()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_headers JSONB := COALESCE(NULLIF(current_setting('request.headers', true), ''), '{}')::jsonb;
  v_xff TEXT := COALESCE(v_headers->>'x-forwarded-for', '');
  v_ip TEXT := COALESCE(
    NULLIF(trim(v_headers->>'cf-connecting-ip'), ''),
    NULLIF(trim(v_headers->>'x-real-ip'), ''),
    NULLIF(trim(split_part(v_xff, ',', GREATEST(1, array_length(string_to_array(v_xff, ','), 1)))), ''),
    'unknown'
  );
  v_phone TEXT := right(regexp_replace(COALESCE(NEW.customer_phone, ''), '\D', '', 'g'), 10);
BEGIN
  IF NOT public.check_rate_limit('cpkg_ip:' || v_ip, 30, 3600) THEN
    RAISE EXCEPTION 'Too many package requests from your connection. Please try again later or WhatsApp +91 8464952708.';
  END IF;

  IF length(v_phone) = 10 THEN
    IF NOT public.check_rate_limit('cpkg_phone:' || v_phone, 5, 3600) THEN
      RAISE EXCEPTION 'Too many package requests for this phone number. Please try again later or WhatsApp +91 8464952708.';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.enforce_custom_package_rate_limit() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.enforce_custom_package_rate_limit() TO service_role;

DROP TRIGGER IF EXISTS trg_custom_packages_rate_limit ON public.custom_packages;
CREATE TRIGGER trg_custom_packages_rate_limit
  BEFORE INSERT ON public.custom_packages
  FOR EACH ROW
  EXECUTE FUNCTION public.enforce_custom_package_rate_limit();

-- 5. Allow 'expired' & 'needs_refund' in orders.payment_status
ALTER TABLE public.orders
  DROP CONSTRAINT IF EXISTS orders_payment_status_check;

ALTER TABLE public.orders
  ADD CONSTRAINT orders_payment_status_check
  CHECK (payment_status IN ('pending', 'paid', 'failed', 'expired', 'needs_refund'));

-- 6. Expire ONLY online (Razorpay) pending orders older than 24h (never COD, never paid)
CREATE OR REPLACE FUNCTION public.expire_stale_pending_orders()
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_count INTEGER;
BEGIN
  UPDATE public.orders
  SET payment_status = 'expired'
  WHERE payment_method = 'razorpay'
    AND payment_status = 'pending'
    AND created_at < now() - interval '24 hours';

  GET DIAGNOSTICS v_count = ROW_COUNT;

  DELETE FROM public.rate_limit_counters WHERE expires_at < now() - interval '1 hour';

  RETURN v_count;
END;
$$;

REVOKE ALL ON FUNCTION public.expire_stale_pending_orders() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.expire_stale_pending_orders() TO service_role;

-- 7. Update complete_razorpay_payment to accept verified payments for 'expired' orders
--    (marks paid & decrements stock if available; flags 'needs_refund' if stock is gone)
CREATE OR REPLACE FUNCTION public.complete_razorpay_payment(
  p_razorpay_order_id text,
  p_razorpay_payment_id text
)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order public.orders%ROWTYPE;
  v_item RECORD;
  v_current_stock integer;
  v_stock_ok boolean := true;
BEGIN
  SELECT *
  INTO v_order
  FROM public.orders
  WHERE razorpay_order_id = p_razorpay_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order not found for razorpay_order_id %', p_razorpay_order_id;
  END IF;

  -- Idempotency: already paid or flagged for refund
  IF v_order.payment_status IN ('paid', 'needs_refund') THEN
    RETURN v_order.order_ref;
  END IF;

  -- Lock and check stock for all items first
  FOR v_item IN
    SELECT variant_id, product_name, variant_label, qty
    FROM public.order_items
    WHERE order_id = v_order.id
  LOOP
    IF v_item.variant_id IS NOT NULL THEN
      SELECT stock
      INTO v_current_stock
      FROM public.product_variants
      WHERE id = v_item.variant_id
      FOR UPDATE;

      IF NOT FOUND OR v_current_stock < v_item.qty THEN
        v_stock_ok := false;
        IF v_order.payment_status <> 'expired' THEN
          RAISE EXCEPTION 'Insufficient stock for % (%)', v_item.product_name, v_item.variant_label;
        END IF;
        EXIT;
      END IF;
    END IF;
  END LOOP;

  -- Late verified payment on an expired order with missing stock -> flag for refund
  IF NOT v_stock_ok AND v_order.payment_status = 'expired' THEN
    UPDATE public.orders
    SET payment_status = 'needs_refund',
        razorpay_payment_id = COALESCE(p_razorpay_payment_id, razorpay_payment_id)
    WHERE id = v_order.id;

    RETURN v_order.order_ref;
  END IF;

  -- Decrement stock atomically
  FOR v_item IN
    SELECT variant_id, qty
    FROM public.order_items
    WHERE order_id = v_order.id
  LOOP
    IF v_item.variant_id IS NOT NULL THEN
      UPDATE public.product_variants
      SET stock = stock - v_item.qty
      WHERE id = v_item.variant_id;
    END IF;
  END LOOP;

  UPDATE public.orders
  SET payment_status = 'paid',
      razorpay_payment_id = COALESCE(p_razorpay_payment_id, razorpay_payment_id)
  WHERE id = v_order.id;

  RETURN v_order.order_ref;
END;
$$;

REVOKE ALL ON FUNCTION public.complete_razorpay_payment(text, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.complete_razorpay_payment(text, text) TO service_role;

-- 8. Schedule hourly expiration via pg_cron (if pg_cron is enabled)
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    PERFORM cron.unschedule('expire-stale-pending-orders')
    WHERE EXISTS (
      SELECT 1 FROM cron.job WHERE jobname = 'expire-stale-pending-orders'
    );
    PERFORM cron.schedule(
      'expire-stale-pending-orders',
      '15 * * * *',
      $cron$SELECT public.expire_stale_pending_orders();$cron$
    );
  END IF;
EXCEPTION
  WHEN OTHERS THEN
    NULL;
END $$;
