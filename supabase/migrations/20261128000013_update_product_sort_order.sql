-- Set explicit sort_order in DB to match storefront & customizer display order:
-- 1. Milk -> 2. Curd -> 3. Paneer -> 4. Ghee -> 5. Honey -> 6. Mushroom -> 7. Sweet Corn -> 8. Green Peas -> 9+ Remaining

UPDATE public.products SET sort_order = 1 WHERE slug = 'cows-milk';
UPDATE public.products SET sort_order = 2 WHERE slug = 'fresh-curd';
UPDATE public.products SET sort_order = 3 WHERE slug = 'frozen-paneer';
UPDATE public.products SET sort_order = 4 WHERE slug = 'pure-desi-ghee';
UPDATE public.products SET sort_order = 5 WHERE slug = 'honey';
UPDATE public.products SET sort_order = 6 WHERE slug = 'mushroom';
UPDATE public.products SET sort_order = 7 WHERE slug = 'sweet-corn';
UPDATE public.products SET sort_order = 8 WHERE slug = 'green-peas';
UPDATE public.products
SET sort_order = 9 + sort_order
WHERE slug NOT IN (
  'cows-milk',
  'fresh-curd',
  'frozen-paneer',
  'pure-desi-ghee',
  'honey',
  'mushroom',
  'sweet-corn',
  'green-peas'
) AND sort_order < 9;
