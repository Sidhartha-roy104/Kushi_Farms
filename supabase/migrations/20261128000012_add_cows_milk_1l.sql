-- Add 1 L (₹60) pack size for Cow's Milk if not already present
DO $$
DECLARE
  v_milk_id uuid;
BEGIN
  SELECT id INTO v_milk_id FROM public.products WHERE slug = 'cows-milk';

  IF v_milk_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.product_variants
    WHERE product_id = v_milk_id AND lower(label) = '1 l'
  ) THEN
    INSERT INTO public.product_variants (
      product_id, label, price, mrp, discount_percent, stock, is_active, sort_order
    ) VALUES (
      v_milk_id, '1 L', 60, 60, 0, 50, true, 3
    );
  END IF;
END $$;
