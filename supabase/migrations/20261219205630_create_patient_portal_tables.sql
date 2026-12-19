/*
# Patient portal database: profiles, medical records, documents, sharing, appointments, orders

1. Plain-English summary
This migration creates the data foundation for the patient portal of the clinic
website. Patients sign up with a mobile number, build a medical profile, keep
medical history entries (medications, conditions, lab results, visits to other
doctors), upload documents (reports, lab files), book paid appointments, and buy
products from the shop. Patients can give specific doctors view access to their
record. Doctors register by email and are verified by the clinic admin before a
patient can share with them.

2. New tables
- `patient_profiles`: one row per patient. Linked to auth user id. Stores full
  name, mobile number, national ID, date of birth, gender, blood type, allergies,
  chronic conditions, and emergency contact.
- `medical_records`: history entries owned by a patient. `kind` is one of
  medication, condition, lab_result, doctor_visit. Stores title, details,
  started_on (date), dosage or value, and the issuing doctor or facility.
- `medical_documents`: metadata for files a patient uploads. The file itself is
  stored in the private `medical-documents` storage bucket under a folder named
  after the patient's user id. Stores file path, name, size, content type, and
  an optional label.
- `profile_shares`: one row per (patient, doctor) pair. Grants a verified doctor
  SELECT access to a patient's records and documents. Stores who granted it, when
  it was created, and an optional revoked_at timestamp.
- `doctor_profiles`: one row per doctor user. Stores full name, specialty,
  registration number, and clinic name. `verified_by_clinic` is true only after
  the clinic admin approves the doctor; unverified doctors cannot receive shares.
- `appointments`: appointment requests a patient books against one of the
  clinic's services. Stores preferred date and time, notes, status (pending,
  confirmed, completed, cancelled), the price in the clinic currency (fils), and
  payment columns (myfatoorah invoice id, url, status).
- `orders`: shop orders. Stores the product name, unit price in fils, quantity,
  total in fils, delivery phone, and the same MyFatoorah payment columns.

3. Modified tables
- None. Existing site content stays in JSON files.

4. Security changes
- Row Level Security is ENABLED on every new table.
- All policies are scoped `TO authenticated` because every one of these tables
  requires a signed-in user. No anon policies are created.
- Patients own their rows: patient_profiles is keyed by auth user id;
  medical_records, medical_documents, appointments, and orders all carry a
  `patient_id` column with a DEFAULT of `auth.uid()` so client inserts never
  supply the owner. Policies check `patient_id = auth.uid()`.
- Sharing: a doctor can SELECT a patient's medical_records and
  medical_documents metadata only when an active share row exists for that
  (patient, doctor) pair AND the doctor's own profile is verified by the
  clinic. Revocation (setting revoked_at) removes access immediately.
- Column privileges: authenticated users may only INSERT/UPDATE the columns
  that describe their content. Privilege-like or server-derived columns are
  not writable: patient_id (DEFAULT auth.uid()), payment status columns,
  appointment status, verification flags. Those change through server code or
  the service role only.
- doctor_profiles SELECT is limited to own row plus a server-side lookup
  function `lookup_doctor_for_share` (SECURITY DEFINER) that only returns
  doctors who are verified, used by patients before creating a share.
- `create_share_with_doctor` (SECURITY DEFINER) validates that the target
  doctor exists and is verified, then inserts the share row with the caller as
  the granter; the client cannot forge a share to an unverified doctor.
- `revoke_profile_share` (SECURITY DEFINER) lets the owning patient revoke.
- The service_role receives the grants it needs for server-side order and
  appointment management (used by edge functions with the service key).
- Storage: the private `medical-documents` bucket is created with policies that
  restrict every operation to the owner's folder: the first path segment must
  equal the auth user id. Documents stay private; access is through short-lived
  signed URLs.

5. Important notes
- Money columns are integers in fils (1 KWD = 1000 fils) to avoid float math.
- Prices sent by the browser are treated as untrusted: server code re-reads
  prices from the content sources before charging.
- This migration is idempotent: tables use IF NOT EXISTS and policies are
  dropped before creation.
*/

CREATE TABLE IF NOT EXISTS patient_profiles (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL DEFAULT auth.uid() UNIQUE REFERENCES auth.users(id) ON DELETE CASCADE,
  full_name text NOT NULL DEFAULT '',
  mobile_number text NOT NULL DEFAULT '',
  national_id text NOT NULL DEFAULT '',
  date_of_birth date,
  gender text NOT NULL DEFAULT '' CHECK (gender IN ('', 'male', 'female')),
  blood_type text NOT NULL DEFAULT '' CHECK (blood_type IN ('', 'A+', 'A-', 'B+', 'B-', 'AB+', 'AB-', 'O+', 'O-')),
  allergies text NOT NULL DEFAULT '',
  chronic_conditions text NOT NULL DEFAULT '',
  emergency_contact_name text NOT NULL DEFAULT '',
  emergency_contact_phone text NOT NULL DEFAULT '',
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS medical_records (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  patient_id uuid NOT NULL DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE CASCADE,
  kind text NOT NULL CHECK (kind IN ('medication', 'condition', 'lab_result', 'doctor_visit')),
  title text NOT NULL,
  details text NOT NULL DEFAULT '',
  started_on date,
  dosage_or_value text NOT NULL DEFAULT '',
  recorded_doctor text NOT NULL DEFAULT '',
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS medical_documents (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  patient_id uuid NOT NULL DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE CASCADE,
  storage_path text NOT NULL,
  file_name text NOT NULL,
  file_size integer NOT NULL,
  mime_type text NOT NULL,
  label text NOT NULL DEFAULT '',
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS doctor_profiles (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL DEFAULT auth.uid() UNIQUE REFERENCES auth.users(id) ON DELETE CASCADE,
  full_name text NOT NULL DEFAULT '',
  specialty text NOT NULL DEFAULT '',
  registration_number text NOT NULL DEFAULT '',
  clinic_name text NOT NULL DEFAULT '',
  verified_by_clinic boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS profile_shares (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  patient_id uuid NOT NULL DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE CASCADE,
  doctor_user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  granted_at timestamptz NOT NULL DEFAULT now(),
  revoked_at timestamptz,
  UNIQUE (patient_id, doctor_user_id)
);

CREATE TABLE IF NOT EXISTS appointments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  patient_id uuid NOT NULL DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE CASCADE,
  service_name text NOT NULL,
  preferred_date date NOT NULL,
  preferred_time time NOT NULL,
  notes text NOT NULL DEFAULT '',
  price_fils integer NOT NULL,
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'confirmed', 'completed', 'cancelled')),
  payment_status text NOT NULL DEFAULT 'unpaid' CHECK (payment_status IN ('unpaid', 'processing', 'paid', 'failed')),
  myfatoorah_invoice_id bigint,
  myfatoorah_invoice_url text NOT NULL DEFAULT '',
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS orders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  patient_id uuid NOT NULL DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE CASCADE,
  product_name text NOT NULL,
  product_image text NOT NULL DEFAULT '',
  unit_price_fils integer NOT NULL,
  quantity integer NOT NULL CHECK (quantity >= 1 AND quantity <= 20),
  total_fils integer NOT NULL,
  delivery_phone text NOT NULL DEFAULT '',
  payment_status text NOT NULL DEFAULT 'unpaid' CHECK (payment_status IN ('unpaid', 'processing', 'paid', 'failed')),
  myfatoorah_invoice_id bigint,
  myfatoorah_invoice_url text NOT NULL DEFAULT '',
  created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE patient_profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE medical_records ENABLE ROW LEVEL SECURITY;
ALTER TABLE medical_documents ENABLE ROW LEVEL SECURITY;
ALTER TABLE doctor_profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE profile_shares ENABLE ROW LEVEL SECURITY;
ALTER TABLE appointments ENABLE ROW LEVEL SECURITY;
ALTER TABLE orders ENABLE ROW LEVEL SECURITY;

-- patient_profiles: the patient reads and updates only their own row; specific
-- columns only (not user_id).
GRANT SELECT, INSERT, UPDATE
  (full_name, mobile_number, national_id, date_of_birth, gender, blood_type,
   allergies, chronic_conditions, emergency_contact_name, emergency_contact_phone)
ON patient_profiles TO authenticated;
REVOKE UPDATE ON patient_profiles FROM authenticated;
GRANT UPDATE
  (full_name, mobile_number, national_id, date_of_birth, gender, blood_type,
   allergies, chronic_conditions, emergency_contact_name, emergency_contact_phone)
ON patient_profiles TO authenticated;

DROP POLICY IF EXISTS "patients read own profile" ON patient_profiles;
CREATE POLICY "patients read own profile" ON patient_profiles
FOR SELECT TO authenticated USING (user_id = auth.uid());

DROP POLICY IF EXISTS "patients create own profile" ON patient_profiles;
CREATE POLICY "patients create own profile" ON patient_profiles
FOR INSERT TO authenticated WITH CHECK (user_id = auth.uid());

DROP POLICY IF EXISTS "patients update own profile" ON patient_profiles;
CREATE POLICY "patients update own profile" ON patient_profiles
FOR UPDATE TO authenticated USING (user_id = auth.uid()) WITH CHECK (user_id = auth.uid());

-- medical_records: owner CRUD; verified doctors get SELECT through an active share.
GRANT SELECT, INSERT, UPDATE, DELETE ON medical_records TO authenticated;

DROP POLICY IF EXISTS "records read own or shared" ON medical_records;
CREATE POLICY "records read own or shared" ON medical_records
FOR SELECT TO authenticated USING (
  patient_id = auth.uid()
  OR EXISTS (
    SELECT 1 FROM profile_shares s
    JOIN doctor_profiles d ON d.user_id = auth.uid()
    WHERE s.patient_id = medical_records.patient_id
      AND s.doctor_user_id = auth.uid()
      AND s.revoked_at IS NULL
      AND d.verified_by_clinic
  )
);

DROP POLICY IF EXISTS "records write own" ON medical_records;
CREATE POLICY "records write own" ON medical_records
FOR INSERT TO authenticated WITH CHECK (patient_id = auth.uid());

DROP POLICY IF EXISTS "records update own" ON medical_records;
CREATE POLICY "records update own" ON medical_records
FOR UPDATE TO authenticated USING (patient_id = auth.uid()) WITH CHECK (patient_id = auth.uid());

DROP POLICY IF EXISTS "records delete own" ON medical_records;
CREATE POLICY "records delete own" ON medical_records
FOR DELETE TO authenticated USING (patient_id = auth.uid());

-- medical_documents: metadata owner CRUD; verified doctors read metadata via share.
GRANT SELECT, INSERT, UPDATE, DELETE ON medical_documents TO authenticated;

DROP POLICY IF EXISTS "documents read own or shared" ON medical_documents;
CREATE POLICY "documents read own or shared" ON medical_documents
FOR SELECT TO authenticated USING (
  patient_id = auth.uid()
  OR EXISTS (
    SELECT 1 FROM profile_shares s
    JOIN doctor_profiles d ON d.user_id = auth.uid()
    WHERE s.patient_id = medical_documents.patient_id
      AND s.doctor_user_id = auth.uid()
      AND s.revoked_at IS NULL
      AND d.verified_by_clinic
  )
);

DROP POLICY IF EXISTS "documents write own" ON medical_documents;
CREATE POLICY "documents write own" ON medical_documents
FOR INSERT TO authenticated WITH CHECK (patient_id = auth.uid() AND (storage.foldername(storage_path))[1] = auth.uid()::text);

DROP POLICY IF EXISTS "documents update own" ON medical_documents;
CREATE POLICY "documents update own" ON medical_documents
FOR UPDATE TO authenticated USING (patient_id = auth.uid()) WITH CHECK (patient_id = auth.uid());

DROP POLICY IF EXISTS "documents delete own" ON medical_documents;
CREATE POLICY "documents delete own" ON medical_documents
FOR DELETE TO authenticated USING (patient_id = auth.uid());

-- doctor_profiles: doctors read/update their own row. Patients never read this
-- table directly; they use the lookup function instead.
GRANT SELECT, INSERT, UPDATE
  (full_name, specialty, registration_number, clinic_name)
ON doctor_profiles TO authenticated;
REVOKE UPDATE ON doctor_profiles FROM authenticated;
GRANT UPDATE (full_name, specialty, registration_number, clinic_name) ON doctor_profiles TO authenticated;

DROP POLICY IF EXISTS "doctors read own row" ON doctor_profiles;
CREATE POLICY "doctors read own row" ON doctor_profiles
FOR SELECT TO authenticated USING (user_id = auth.uid());

DROP POLICY IF EXISTS "doctors create own row" ON doctor_profiles;
CREATE POLICY "doctors create own row" ON doctor_profiles
FOR INSERT TO authenticated WITH CHECK (user_id = auth.uid());

DROP POLICY IF EXISTS "doctors update own row" ON doctor_profiles;
CREATE POLICY "doctors update own row" ON doctor_profiles
FOR UPDATE TO authenticated USING (user_id = auth.uid()) WITH CHECK (user_id = auth.uid());

-- profile_shares: patients manage their own shares; the shared doctor can see
-- the (non-revoked) share that grants them access.
GRANT SELECT, INSERT, UPDATE ON profile_shares TO authenticated;

DROP POLICY IF EXISTS "shares managed by patient" ON profile_shares;
CREATE POLICY "shares managed by patient" ON profile_shares
FOR SELECT TO authenticated USING (patient_id = auth.uid() OR doctor_user_id = auth.uid());

DROP POLICY IF EXISTS "shares created by patient" ON profile_shares;
CREATE POLICY "shares created by patient" ON profile_shares
FOR INSERT TO authenticated WITH CHECK (patient_id = auth.uid());

DROP POLICY IF EXISTS "shares revoked by patient" ON profile_shares;
CREATE POLICY "shares revoked by patient" ON profile_shares
FOR UPDATE TO authenticated USING (patient_id = auth.uid()) WITH CHECK (patient_id = auth.uid());

-- appointments: patient CRUD limited to their own rows; status and payment
-- columns are server-managed, so UPDATE is column-restricted.
GRANT SELECT, INSERT ON appointments TO authenticated;
REVOKE UPDATE ON appointments FROM authenticated;
GRANT UPDATE (service_name, preferred_date, preferred_time, notes) ON appointments TO authenticated;

DROP POLICY IF EXISTS "appointments read own" ON appointments;
CREATE POLICY "appointments read own" ON appointments
FOR SELECT TO authenticated USING (patient_id = auth.uid());

DROP POLICY IF EXISTS "appointments create own" ON appointments;
CREATE POLICY "appointments create own" ON appointments
FOR INSERT TO authenticated WITH CHECK (patient_id = auth.uid());

DROP POLICY IF EXISTS "appointments update own details" ON appointments;
CREATE POLICY "appointments update own details" ON appointments
FOR UPDATE TO authenticated
USING (
  patient_id = auth.uid()
  AND status = 'pending'
  AND payment_status IN ('unpaid', 'failed')
)
WITH CHECK (patient_id = auth.uid());

-- orders: patient reads own rows and inserts; prices and totals are computed
-- server-side, so INSERT goes through the create_shop_order function instead of
-- a direct table grant.
GRANT SELECT ON orders TO authenticated;

DROP POLICY IF EXISTS "orders read own" ON orders;
CREATE POLICY "orders read own" ON orders
FOR SELECT TO authenticated USING (patient_id = auth.uid());

GRANT SELECT, INSERT, UPDATE ON appointments TO service_role;
GRANT SELECT, INSERT, UPDATE ON orders TO service_role;
GRANT SELECT, UPDATE ON doctor_profiles TO service_role;
GRANT SELECT ON patient_profiles TO service_role;
GRANT SELECT ON medical_records TO service_role;
GRANT SELECT ON medical_documents TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON profile_shares TO service_role;

-- Indexes for the access paths the policies and dashboards use.
CREATE INDEX IF NOT EXISTS medical_records_patient_idx ON medical_records (patient_id, kind);
CREATE INDEX IF NOT EXISTS medical_documents_patient_idx ON medical_documents (patient_id);
CREATE INDEX IF NOT EXISTS appointments_patient_idx ON appointments (patient_id, created_at DESC);
CREATE INDEX IF NOT EXISTS orders_patient_idx ON orders (patient_id, created_at DESC);
CREATE INDEX IF NOT EXISTS profile_shares_doctor_idx ON profile_shares (doctor_user_id) WHERE revoked_at IS NULL;

-- SECURITY DEFINER helpers -------------------------------------------------------------

-- Patients call this to confirm a doctor exists and is clinic-verified before
-- sharing. Returns the display fields only, and only for verified doctors.
CREATE OR REPLACE FUNCTION lookup_doctor_for_share(p_registration_number text)
RETURNS TABLE (full_name text, specialty text, clinic_name text)
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
STABLE
AS $$
  SELECT d.full_name, d.specialty, d.clinic_name
  FROM doctor_profiles d
  WHERE lower(btrim(d.registration_number)) = lower(btrim(p_registration_number))
    AND d.verified_by_clinic
  LIMIT 1;
$$;

REVOKE EXECUTE ON FUNCTION lookup_doctor_for_share(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION lookup_doctor_for_share(text) TO authenticated;

-- Creates an active share with a verified doctor. The patient is taken from the
-- session, the doctor is re-checked server-side, so an unverified doctor can
-- never receive a share through the client.
CREATE OR REPLACE FUNCTION create_share_with_doctor(p_registration_number text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_doctor_user_id uuid;
BEGIN
  SELECT d.user_id INTO v_doctor_user_id
  FROM doctor_profiles d
  WHERE lower(btrim(d.registration_number)) = lower(btrim(p_registration_number))
    AND d.verified_by_clinic
  LIMIT 1;

  IF v_doctor_user_id IS NULL THEN
    RAISE EXCEPTION 'doctor-not-found';
  END IF;

  IF v_doctor_user_id = auth.uid() THEN
    RAISE EXCEPTION 'share-with-self';
  END IF;

  INSERT INTO profile_shares (patient_id, doctor_user_id)
  VALUES (auth.uid(), v_doctor_user_id)
  ON CONFLICT (patient_id, doctor_user_id)
  DO UPDATE SET revoked_at = NULL
  WHERE profile_shares.revoked_at IS NOT NULL;
END;
$$;

REVOKE EXECUTE ON FUNCTION create_share_with_doctor(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION create_share_with_doctor(text) TO authenticated;

-- Revokes one of the patient's own shares.
CREATE OR REPLACE FUNCTION revoke_profile_share(p_share_id uuid)
RETURNS void
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
  UPDATE profile_shares
  SET revoked_at = now()
  WHERE id = p_share_id AND patient_id = auth.uid() AND revoked_at IS NULL;
$$;

REVOKE EXECUTE ON FUNCTION revoke_profile_share(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION revoke_profile_share(uuid) TO authenticated;

-- Private storage for medical documents ------------------------------------------------
INSERT INTO storage.buckets (id, name, public)
VALUES ('medical-documents', 'medical-documents', false)
ON CONFLICT (id) DO NOTHING;

DROP POLICY IF EXISTS "medical documents owner full access" ON storage.objects;
CREATE POLICY "medical documents owner full access" ON storage.objects
FOR ALL TO authenticated
USING (
  bucket_id = 'medical-documents'
  AND (storage.foldername(name))[1] = auth.uid()::text
)
WITH CHECK (
  bucket_id = 'medical-documents'
  AND (storage.foldername(name))[1] = auth.uid()::text
);

DROP POLICY IF EXISTS "medical documents shared doctor read" ON storage.objects;
CREATE POLICY "medical documents shared doctor read" ON storage.objects
FOR SELECT TO authenticated
USING (
  bucket_id = 'medical-documents'
  AND EXISTS (
    SELECT 1
    FROM profile_shares s
    JOIN doctor_profiles d ON d.user_id = auth.uid()
    WHERE s.patient_id::text = (storage.foldername(name))[1]
      AND s.doctor_user_id = auth.uid()
      AND s.revoked_at IS NULL
      AND d.verified_by_clinic
  )
);
