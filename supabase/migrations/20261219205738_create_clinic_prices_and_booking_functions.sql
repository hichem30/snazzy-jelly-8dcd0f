/*
# Clinic price tables and server-side booking/order functions

1. Plain-English summary
The browser must never be trusted to state what a patient pays. This migration
adds two price tables the clinic admin controls, and safe server-side functions
that patients call instead of inserting appointment or order rows directly.
The functions look the price up from these tables, compute the total, and fill
in the owner from the signed-in session.

2. New tables
- `clinic_services`: bookable services with `price_fils` (integer, in fils,
  1 KWD = 1000 fils). A NULL price means "pay at the clinic", so no online
  payment is required for that service. `is_bookable` lets the admin turn a
  service on or off for portal booking.
- `shop_products`: shop items with `price_fils` and `in_stock`; orders are
  only accepted for in-stock products.

3. Modified tables
- `appointments`: INSERT is no longer granted to the client directly. Patients
  create appointments through the `create_appointment` function, which copies
  the service price from `clinic_services` and fills `patient_id` from the
  session. The patient-settable UPDATE grant is kept for date/time/notes while
  the appointment is still pending and unpaid.
- `orders`: patients never INSERT directly. They call `create_shop_order`,
  which reads the current price from `shop_products`, validates quantity and
  stock, computes the total, and fills `patient_id` from the session.

4. Security changes
- REVOKE the table-level INSERT on `appointments` granted previously; replace
  with column-free function access. No price or status column is ever
  client-writable.
- `create_appointment` and `create_shop_order` are SECURITY DEFINER with a
  fixed search_path; EXECUTE is revoked from PUBLIC/anon and granted to
  authenticated only.
- Both functions re-derive every money value from the price tables.
- RLS stays enabled on all tables; service_role grants for edge functions are
  extended to the two price tables.
- Seed rows: the shop products mirror the current site catalogue prices
  (15, 20, 80, 10, 45, 25 KWD). Services are seeded with NULL price (pay at
  clinic) so the clinic admin sets fees deliberately.

5. Important notes
- Price lookups use exact service/product names as shown in the portal; the
  admin dashboard edits these tables, not the site JSON.
*/

CREATE TABLE IF NOT EXISTS clinic_services (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL UNIQUE,
  price_fils integer CHECK (price_fils IS NULL OR price_fils >= 0),
  duration_minutes integer CHECK (duration_minutes IS NULL OR duration_minutes BETWEEN 5 AND 240),
  is_bookable boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS shop_products (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL UNIQUE,
  image text NOT NULL DEFAULT '',
  price_fils integer NOT NULL CHECK (price_fils >= 0),
  in_stock boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE clinic_services ENABLE ROW LEVEL SECURITY;
ALTER TABLE shop_products ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "services readable when bookable" ON clinic_services;
CREATE POLICY "services readable when bookable" ON clinic_services
FOR SELECT TO authenticated USING (is_bookable);

DROP POLICY IF EXISTS "products readable when stocked" ON shop_products;
CREATE POLICY "products readable when stocked" ON shop_products
FOR SELECT TO authenticated USING (in_stock);

GRANT SELECT ON clinic_services TO authenticated;
GRANT SELECT ON shop_products TO authenticated;
GRANT SELECT, INSERT, UPDATE ON clinic_services TO service_role;
GRANT SELECT, INSERT, UPDATE ON shop_products TO service_role;

REVOKE INSERT ON appointments FROM authenticated;

-- Server-side appointment creation with the price taken from clinic_services.
CREATE OR REPLACE FUNCTION create_appointment(
  p_service_name text,
  p_preferred_date date,
  p_preferred_time time,
  p_notes text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_price integer;
  v_id uuid;
BEGIN
  IF p_notes IS NOT NULL AND length(p_notes) > 500 THEN
    RAISE EXCEPTION 'notes-too-long';
  END IF;

  SELECT price_fils INTO v_price
  FROM clinic_services
  WHERE name = p_service_name AND is_bookable
  LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'service-unavailable';
  END IF;

  IF p_preferred_date < CURRENT_DATE THEN
    RAISE EXCEPTION 'date-in-past';
  END IF;

  INSERT INTO appointments (patient_id, service_name, preferred_date, preferred_time, notes, price_fils)
  VALUES (auth.uid(), p_service_name, p_preferred_date, p_preferred_time, coalesce(p_notes, ''), coalesce(v_price, 0))
  RETURNING id INTO v_id;

  RETURN v_id;
END;
$$;

REVOKE EXECUTE ON FUNCTION create_appointment(text, date, time, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION create_appointment(text, date, time, text) TO authenticated;

-- Server-side order creation with the price taken from shop_products.
CREATE OR REPLACE FUNCTION create_shop_order(
  p_product_name text,
  p_quantity integer,
  p_delivery_phone text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_price integer;
  v_id uuid;
BEGIN
  IF p_quantity IS NULL OR p_quantity < 1 OR p_quantity > 20 THEN
    RAISE EXCEPTION 'invalid-quantity';
  END IF;

  IF p_delivery_phone IS NULL OR length(btrim(p_delivery_phone)) < 6 OR length(btrim(p_delivery_phone)) > 20 THEN
    RAISE EXCEPTION 'invalid-phone';
  END IF;

  SELECT price_fils INTO v_price
  FROM shop_products
  WHERE name = p_product_name AND in_stock
  LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'product-unavailable';
  END IF;

  INSERT INTO orders (patient_id, product_name, product_image, unit_price_fils, quantity, total_fils, delivery_phone)
  SELECT auth.uid(), name, image, price_fils, p_quantity, price_fils * p_quantity, btrim(p_delivery_phone)
  FROM shop_products WHERE name = p_product_name
  RETURNING id INTO v_id;

  RETURN v_id;
END;
$$;

REVOKE EXECUTE ON FUNCTION create_shop_order(text, integer, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION create_shop_order(text, integer, text) TO authenticated;

INSERT INTO clinic_services (name, price_fils) VALUES
  ('General Consultation', NULL),
  ('Blood Tests', NULL),
  ('ECG', NULL),
  ('Vaccinations', NULL),
  ('Telemedicine', NULL),
  ('Pre-Employment Checkup', NULL)
ON CONFLICT (name) DO NOTHING;

INSERT INTO shop_products (name, image, price_fils, in_stock) VALUES
  ('Glucosamine 1500mg', 'img/products/glucosamine.svg', 15000, true),
  ('Omega-3 Fish Oil', 'img/products/omega3.svg', 20000, true),
  ('Blood Pressure Monitor', 'img/products/bp-monitor.svg', 80000, true),
  ('Vitamin D3 1000 IU', 'img/products/vitamin-d.svg', 10000, true),
  ('Glucometer Kit', 'img/products/glucometer.svg', 45000, true),
  ('Probiotic Complex', 'img/products/probiotic.svg', 25000, false)
ON CONFLICT (name) DO NOTHING;
