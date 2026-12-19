(() => {
  "use strict";
  const { createClient } = window.supabase;
  const supabase = createClient(window.SUPABASE_CONFIG.url, window.SUPABASE_CONFIG.anonKey, {
    auth: { persistSession: true, autoRefreshToken: true }
  });

  const $ = (selector, root = document) => root.querySelector(selector);
  const $$ = (selector, root = document) => Array.from(root.querySelectorAll(selector));

  const authSection = $("[data-portal-auth]");
  const dashboard = $("[data-portal-dashboard]");
  const signoutButton = $("[data-signout]");
  const statusBox = $("[data-portal-status]");
  const isDoctor = () => document.documentElement.dataset.portalRole === "doctor";

  const fallbackTranslate = window.mainTranslate || ((key) => key);
  const t = (key) => {
    const text = fallbackTranslate(key);
    return text || key;
  };

  const messages = {
    signInError: { en: "Could not sign you in. Check your mobile number and password.", ar: "لم نتمكن من تسجيل دخولك. تحقق من رقم هاتفك وكلمة المرور." },
    phoneFormat: { en: "Enter your mobile number with country code, e.g. +965 5123 4567.", ar: "أدخل رقم هاتفك مع رمز الدولة، مثال: +965 5123 4567." },
    passwordMismatch: { en: "The two passwords do not match.", ar: "كلمتا المرور غير متطابقتين." },
    weakPassword: { en: "Use a password of at least 8 characters.", ar: "استخدم كلمة مرور من ٨ أحرف على الأقل." },
    genericError: { en: "Something went wrong. Please try again.", ar: "حدث خطأ ما. حاول مرة أخرى." },
    saved: { en: "Saved.", ar: "تم الحفظ." },
    confirmRequired: { en: "Choose a file first.", ar: "اختر ملفاً أولاً." },
    fileType: { en: "Use a PDF, JPEG, PNG or WebP file up to 8 MB.", ar: "استخدم ملف PDF أو JPEG أو PNG أو WebP حتى ٨ ميغابايت." },
    uploaded: { en: "Document uploaded.", ar: "تم رفع المستند." },
    shareCreated: { en: "Access granted.", ar: "تم منح الوصول." },
    shareRevoked: { en: "Access revoked.", ar: "تم إلغاء الوصول." },
    doctorNotFound: { en: "No verified doctor matches that registration number.", ar: "لا يوجد طبيب معتمد بهذا الرقم." },
    booked: { en: "Appointment requested. Complete payment if a fee is shown.", ar: "تم طلب الموعد. أكمل الدفع إذا كانت هناك رسوم." },
    paymentWindow: { en: "Complete the payment in the opened window, then refresh to see the status.", ar: "أكمل الدفع في النافذة المفتوحة ثم حدّث الصفحة لرؤية الحالة." }
  };
  const message = (key) => {
    const lang = document.documentElement.lang || "en";
    return messages[key][lang] || messages[key].en;
  };

  const normalizePhone = (raw) => {
    const digits = String(raw).replace(/[^\d+]/g, "");
    return /^\+[1-9]\d{6,14}$/.test(digits) ? digits : null;
  };

  const showError = (box, text) => {
    box.textContent = text;
    box.hidden = false;
  };

  const showStatus = (text, kind = "success") => {
    statusBox.textContent = text;
    statusBox.dataset.kind = kind;
    statusBox.hidden = false;
    window.clearTimeout(showStatus.timer);
    showStatus.timer = window.setTimeout(() => { statusBox.hidden = true; }, 6000);
  };

  const friendlyError = (error) => {
    const raw = String(error?.message || error || "");
    if (raw.includes("doctor-not-found")) return message("doctorNotFound");
    if (raw.includes("share-with-self")) return "You cannot share with yourself.";
    if (raw.includes("service-unavailable")) return "That service is not open for online booking.";
    if (raw.includes("product-unavailable")) return "That product is currently unavailable.";
    if (raw.includes("invalid-quantity")) return "Choose a quantity between 1 and 20.";
    if (raw.includes("date-in-past")) return "Choose a date from today onwards.";
    if (/duplicate key/i.test(raw)) return "This account already exists. Try signing in instead.";
    if (/invalid credentials/i.test(raw)) return message("signInError");
    return message("genericError");
  };

  const authForm = $("[data-auth-form]");
  const authError = $("[data-auth-error]");
  const authSubmit = $("[data-auth-submit]");
  const accountTypeGroup = $("[data-account-type-group]");
  const confirmGroup = $("[data-confirm-group]");
  const doctorFields = ["[data-doctor-name-field]", "[data-doctor-specialty-field]", "[data-doctor-reg-field]"].map(s => $(s));

  const authMode = () => authForm.dataset.mode;

  const setAuthMode = (mode) => {
    authForm.dataset.mode = mode;
    $$("[data-auth-tab]").forEach((tab) => {
      const active = tab.dataset.authTab === mode;
      tab.classList.toggle("is-active", active);
      tab.setAttribute("aria-selected", String(active));
    });
    const signup = mode === "signup";
    accountTypeGroup.hidden = !signup;
    confirmGroup.hidden = !signup;
    authSubmit.textContent = signup ? (document.documentElement.lang === "ar" ? "إنشاء الحساب" : "Create account") : (document.documentElement.lang === "ar" ? "تسجيل الدخول" : "Sign in");
    authForm.password.setAttribute("autocomplete", signup ? "new-password" : "current-password");
  };

  $$("[data-auth-tab]").forEach((tab) => tab.addEventListener("click", () => {
    authError.hidden = true;
    setAuthMode(tab.dataset.authTab);
  }));

  authForm["account-type"]?.addEventListener("change", (event) => {
    const doctor = event.target.value === "doctor";
    doctorFields.forEach((field) => { field.hidden = !doctor; });
  });

  const currentRole = async () => {
    const { data: { session } } = await supabase.auth.getSession();
    if (!session) return null;
    const { data: doctorRow } = await supabase.from("doctor_profiles").select("id").maybeSingle();
    return doctorRow ? "doctor" : "patient";
  };

  const translateAuthLabels = () => {
    const doctorSelected = authForm["account-type"]?.value === "doctor";
    doctorFields.forEach((field) => { field.hidden = !(authMode() === "signup" && doctorSelected); });
    accountTypeGroup.hidden = authMode() !== "signup";
    confirmGroup.hidden = authMode() !== "signup";
  };

  authForm.addEventListener("submit", async (event) => {
    event.preventDefault();
    authError.hidden = true;
    const phone = normalizePhone(authForm.phone.value);
    const password = authForm.password.value;
    if (!phone) return showError(authError, message("phoneFormat"));
    if (password.length < 8) return showError(authError, message("weakPassword"));
    authSubmit.disabled = true;
    try {
      const email = `${phone.slice(1)}@phone.clinic.local`;
      if (authMode() === "signup") {
        if (password !== authForm["confirm-password"].value) throw Object.assign(new Error("mismatch"), { message: "mismatch" });
        const asDoctor = authForm["account-type"]?.value === "doctor";
        const metaData = asDoctor
          ? { role: "doctor", full_name: authForm["doctor-name"].value.trim(), specialty: authForm["doctor-specialty"].value.trim(), registration_number: authForm["doctor-registration"].value.trim() }
          : { role: "patient" };
        if (asDoctor && (!metaData.full_name || !metaData.registration_number)) {
          showError(authError, "Doctors must provide their name and registration number.");
          return;
        }
        const { error } = await supabase.auth.signUp({ email, password, phone: undefined, options: { data: metaData } });
        if (error) throw error;
        if (asDoctor) {
          const { error: doctorError } = await supabase.from("doctor_profiles").insert({
            full_name: metaData.full_name, specialty: metaData.specialty, registration_number: metaData.registration_number
          });
          if (doctorError) throw doctorError;
        }
        showStatus(asDoctor
          ? "Account created. The clinic will verify your registration before patients can share with you."
          : "Account created. Welcome!", "success");
        await loadDashboard();
      } else {
        const { error } = await supabase.auth.signInWithPassword({ email, password });
        if (error) throw error;
        await loadDashboard();
      }
    } catch (error) {
      if (error.message === "mismatch") showError(authError, message("passwordMismatch"));
      else showError(authError, friendlyError(error));
    } finally {
      authSubmit.disabled = false;
    }
  });

  signoutButton?.addEventListener("click", async () => {
    await supabase.auth.signOut();
    location.reload();
  });

  // Panels ------------------------------------------------------------------
  const panels = Object.fromEntries($$("[data-panel]").map((panel) => [panel.dataset.panel, panel]));
  const showPanel = (name) => {
    $$("[data-panel-link]").forEach((link) => link.classList.toggle("is-active", link.dataset.panelLink === name));
    Object.entries(panels).forEach(([key, panel]) => { panel.hidden = key !== name; });
  };
  $$("[data-panel-link]").forEach((link) => link.addEventListener("click", () => showPanel(link.dataset.panelLink)));

  // Profile -----------------------------------------------------------------
  const profileForm = $("[data-profile-form]");
  const loadProfile = async () => {
    const { data, error } = await supabase.from("patient_profiles").select("*").maybeSingle();
    if (error) { showStatus(friendlyError(error), "error"); return; }
    if (data) {
      ["full_name", "mobile_number", "national_id", "date_of_birth", "gender", "blood_type", "allergies", "chronic_conditions", "emergency_contact_name", "emergency_contact_phone"]
        .forEach((key) => { if (profileForm.elements[key] && data[key] !== null) profileForm.elements[key].value = data[key]; });
    }
  };
  profileForm?.addEventListener("submit", async (event) => {
    event.preventDefault();
    const values = Object.fromEntries(new FormData(profileForm).entries());
    const { error } = await supabase.from("patient_profiles").upsert({
      full_name: values.full_name || "", mobile_number: values.mobile_number || "",
      national_id: values.national_id || "", date_of_birth: values.date_of_birth || null,
      gender: values.gender || "", blood_type: values.blood_type || "",
      allergies: values.allergies || "", chronic_conditions: values.chronic_conditions || "",
      emergency_contact_name: values.emergency_contact_name || "", emergency_contact_phone: values.emergency_contact_phone || ""
    });
    showStatus(error ? friendlyError(error) : message("saved"), error ? "error" : "success");
    if (!error) loadProfile();
  });

  // Medical records -----------------------------------------------------------
  const recordForm = $("[data-record-form]");
  const KIND_ORDER = ["medication", "condition", "lab_result", "doctor_visit"];
  const renderRecords = (rows) => {
    KIND_ORDER.forEach((kind) => {
      const list = $(`[data-record-list="${kind}"]`);
      list.replaceChildren();
      const visible = rows.filter((row) => row.kind === kind);
      $(`[data-record-group="${kind}"]`).hidden = visible.length === 0;
      visible.forEach((row) => {
        const item = document.createElement("li");
        item.className = "record-item";
        const title = document.createElement("strong");
        title.textContent = row.title;
        const meta = [row.started_on, row.dosage_or_value, row.recorded_doctor].filter(Boolean).join(" · ");
        const metaLine = document.createElement("small");
        metaLine.textContent = meta;
        const remove = document.createElement("button");
        remove.type = "button";
        remove.className = "record-remove";
        remove.setAttribute("aria-label", "Delete record");
        remove.textContent = "×";
        remove.addEventListener("click", async () => {
          const { error } = await supabase.from("medical_records").delete().eq("id", row.id);
          if (error) showStatus(friendlyError(error), "error");
          else { item.remove(); loadRecords(); }
        });
        item.append(title, meta ? metaLine : "", remove);
        list.append(item);
      });
    });
  };
  const loadRecords = async () => {
    const { data, error } = await supabase.from("medical_records").select("*").order("created_at", { ascending: false });
    if (error) { showStatus(friendlyError(error), "error"); return; }
    renderRecords(data || []);
  };
  recordForm?.addEventListener("submit", async (event) => {
    event.preventDefault();
    const values = Object.fromEntries(new FormData(recordForm).entries());
    const { error } = await supabase.from("medical_records").insert({
      kind: values.kind, title: values.title, details: values.details || "",
      started_on: values.started_on || null, dosage_or_value: values.dosage_or_value || "",
      recorded_doctor: values.recorded_doctor || ""
    });
    if (error) showStatus(friendlyError(error), "error");
    else { recordForm.reset(); loadRecords(); }
  });

  // Documents -----------------------------------------------------------------
  const documentForm = $("[data-document-form]");
  const documentList = $("[data-document-list]");
  const MAX_DOCUMENT_BYTES = 8 * 1024 * 1024;
  const ALLOWED_TYPES = new Set(["application/pdf", "image/jpeg", "image/png", "image/webp"]);
  const renderDocuments = (rows) => {
    documentList.replaceChildren();
    if (!rows.length) {
      const empty = document.createElement("li");
      empty.className = "portal-empty";
      empty.textContent = document.documentElement.lang === "ar" ? "لا توجد مستندات بعد." : "No documents yet.";
      documentList.append(empty);
      return;
    }
    rows.forEach((row) => {
      const item = document.createElement("li");
      item.className = "document-item";
      const link = document.createElement("a");
      link.textContent = row.label || row.file_name;
      link.href = "#";
      link.addEventListener("click", async (event) => {
        event.preventDefault();
        const { data, error } = await supabase.storage.from("medical-documents").createSignedUrl(row.storage_path, 300);
        if (error || !data) { showStatus(friendlyError(error || new Error("no-url")), "error"); return; }
        window.open(data.signedUrl, "_blank", "noopener");
      });
      const meta = document.createElement("small");
      meta.textContent = `${(row.file_size / 1024).toFixed(0)} KB · ${new Date(row.created_at).toLocaleDateString()}`;
      const remove = document.createElement("button");
      remove.type = "button";
      remove.className = "record-remove";
      remove.setAttribute("aria-label", "Delete document");
      remove.textContent = "×";
      remove.addEventListener("click", async () => {
        const { error: storageError } = await supabase.storage.from("medical-documents").remove([row.storage_path]);
        const { error } = await supabase.from("medical_documents").delete().eq("id", row.id);
        if (error || storageError) showStatus(friendlyError(error || storageError), "error");
        else loadDocuments();
      });
      item.append(link, meta, remove);
      documentList.append(item);
    });
  };
  const loadDocuments = async () => {
    const { data, error } = await supabase.from("medical_documents").select("*").order("created_at", { ascending: false });
    if (error) { showStatus(friendlyError(error), "error"); return; }
    renderDocuments(data || []);
  };
  documentForm?.addEventListener("submit", async (event) => {
    event.preventDefault();
    const file = documentForm.document.files[0];
    if (!file) return showStatus(message("confirmRequired"), "error");
    if (!ALLOWED_TYPES.has(file.type) || file.size > MAX_DOCUMENT_BYTES) return showStatus(message("fileType"), "error");
    const { data: sessionData } = await supabase.auth.getSession();
    const userId = sessionData?.session?.user?.id;
    if (!userId) return;
    const ext = file.name.includes(".") ? file.name.split(".").pop().toLowerCase().replace(/[^a-z0-9]/g, "") : "bin";
    const path = `${userId}/${crypto.randomUUID()}.${ext}`;
    const { error: uploadError } = await supabase.storage.from("medical-documents").upload(path, file, { upsert: false });
    if (uploadError) { showStatus(friendlyError(uploadError), "error"); return; }
    const label = (new FormData(documentForm).get("label") || "").toString();
    const { error } = await supabase.from("medical_documents").insert({
      storage_path: path, file_name: file.name, file_size: file.size, mime_type: file.type, label
    });
    if (error) {
      await supabase.storage.from("medical-documents").remove([path]);
      showStatus(friendlyError(error), "error");
    } else {
      documentForm.reset();
      showStatus(message("uploaded"), "success");
      loadDocuments();
    }
  });

  // Sharing -------------------------------------------------------------------
  const shareForm = $("[data-share-form]");
  const shareLookup = $("[data-share-lookup]");
  const shareList = $("[data-share-list]");
  let pendingDoctor = null;
  const renderShares = async () => {
    const { data, error } = await supabase.from("profile_shares").select("id, doctor_user_id, granted_at, revoked_at").order("granted_at", { ascending: false });
    if (error) { showStatus(friendlyError(error), "error"); return; }
    shareList.replaceChildren();
    const active = (data || []).filter((row) => !row.revoked_at);
    if (!active.length) {
      const empty = document.createElement("li");
      empty.className = "portal-empty";
      empty.textContent = document.documentElement.lang === "ar" ? "لم تشارك سجلك مع أي طبيب بعد." : "You have not shared your record with any doctor yet.";
      shareList.append(empty);
      return;
    }
    for (const row of active) {
      const { data: doctorData } = await supabase.from("doctor_profiles").select("full_name, specialty").eq("user_id", row.doctor_user_id).maybeSingle();
      const item = document.createElement("li");
      item.className = "share-item";
      const name = document.createElement("strong");
      name.textContent = doctorData ? `${doctorData.full_name} — ${doctorData.specialty}` : "Doctor";
      const revoke = document.createElement("button");
      revoke.type = "button";
      revoke.className = "button button-secondary revoke-share";
      revoke.textContent = document.documentElement.lang === "ar" ? "إلغاء الوصول" : "Revoke access";
      revoke.addEventListener("click", async () => {
        const { error: revokeError } = await supabase.rpc("revoke_profile_share", { p_share_id: row.id });
        if (revokeError) showStatus(friendlyError(revokeError), "error");
        else { showStatus(message("shareRevoked"), "success"); renderShares(); }
      });
      item.append(name, revoke);
      shareList.append(item);
    }
  };
  shareForm?.addEventListener("submit", async (event) => {
    event.preventDefault();
    const registration = shareForm.registration.value.trim();
    if (!registration) return;
    const { data, error } = await supabase.rpc("lookup_doctor_for_share", { p_registration_number: registration });
    if (error || !data?.length) { shareLookup.hidden = true; showStatus(message("doctorNotFound"), "error"); return; }
    pendingDoctor = { registration, doctor: data[0] };
    $("[data-doctor-lookup-name]").textContent = data[0].full_name;
    $("[data-doctor-lookup-specialty]").textContent = data[0].specialty;
    $("[data-doctor-lookup-clinic]").textContent = data[0].clinic_name;
    shareLookup.hidden = false;
  });
  $("[data-confirm-share]")?.addEventListener("click", async () => {
    if (!pendingDoctor) return;
    const { error } = await supabase.rpc("create_share_with_doctor", { p_registration_number: pendingDoctor.registration });
    if (error) showStatus(friendlyError(error), "error");
    else {
      shareLookup.hidden = true;
      shareForm.reset();
      pendingDoctor = null;
      showStatus(message("shareCreated"), "success");
      renderShares();
    }
  });

  // Appointments ---------------------------------------------------------------
  const appointmentForm = $("[data-appointment-form]");
  const appointmentServiceSelect = $("[data-appointment-service]");
  const appointmentList = $("[data-appointment-list]");
  const filsToKwd = (fils) => fils === null ? "—" : `${(fils / 1000).toLocaleString(undefined, { minimumFractionDigits: 3, maximumFractionDigits: 3 })} KWD`;
  const loadAppointmentServices = async () => {
    const { data, error } = await supabase.from("clinic_services").select("name, price_fils").eq("is_bookable", true).order("name");
    if (error) return;
    appointmentServiceSelect.replaceChildren();
    data.forEach((service) => {
      const option = document.createElement("option");
      option.value = service.name;
      option.textContent = `${service.name} — ${service.price_fils === null ? (document.documentElement.lang === "ar" ? "الدفع في العيادة" : "Pay at clinic") : filsToKwd(service.price_fils)}`;
      appointmentServiceSelect.append(option);
    });
  };
  const payViaMyFatoorah = async (kind, id) => {
    const { data: sessionData } = await supabase.auth.getSession();
    const token = sessionData?.session?.access_token;
    if (!token) return;
    const functionUrl = `${window.SUPABASE_CONFIG.url}/functions/v1/myfatoorah-pay`;
    const response = await fetch(functionUrl, {
      method: "POST",
      headers: { "Content-Type": "application/json", Authorization: `Bearer ${token}`, apikey: window.SUPABASE_CONFIG.anonKey },
      body: JSON.stringify({ kind, id })
    });
    const result = await response.json().catch(() => null);
    if (!response.ok || !result?.invoiceUrl) { showStatus(friendlyError(new Error(result?.error || "pay-failed")), "error"); return; }
    showStatus(message("paymentWindow"), "success");
    window.open(result.invoiceUrl, "_blank", "noopener");
  };
  const renderAppointments = (rows) => {
    appointmentList.replaceChildren();
    if (!rows.length) {
      const empty = document.createElement("li");
      empty.className = "portal-empty";
      empty.textContent = document.documentElement.lang === "ar" ? "لا توجد مواعيد بعد." : "No appointments yet.";
      appointmentList.append(empty);
      return;
    }
    rows.forEach((row) => {
      const item = document.createElement("li");
      item.className = "appointment-item";
      const title = document.createElement("strong");
      title.textContent = row.service_name;
      const when = document.createElement("small");
      when.textContent = `${row.preferred_date} ${row.preferred_time}`;
      const badges = document.createElement("div");
      badges.className = "portal-badges";
      const statusBadge = document.createElement("span");
      statusBadge.className = `portal-badge portal-badge-${row.status}`;
      statusBadge.textContent = row.status;
      const payBadge = document.createElement("span");
      payBadge.className = `portal-badge portal-badge-payment-${row.payment_status}`;
      payBadge.textContent = row.payment_status;
      badges.append(statusBadge, payBadge);
      item.append(title, when, badges);
      if (row.price_fils > 0 && row.payment_status === "unpaid") {
        const price = document.createElement("span");
        price.className = "portal-price";
        price.textContent = filsToKwd(row.price_fils);
        const pay = document.createElement("button");
        pay.type = "button";
        pay.className = "button button-primary pay-button";
        pay.textContent = document.documentElement.lang === "ar" ? "ادفع الآن" : "Pay now";
        pay.addEventListener("click", () => payViaMyFatoorah("appointment", row.id));
        item.append(price, pay);
      }
      appointmentList.append(item);
    });
  };
  const loadAppointments = async () => {
    const { data, error } = await supabase.from("appointments").select("*").order("created_at", { ascending: false });
    if (error) { showStatus(friendlyError(error), "error"); return; }
    renderAppointments(data || []);
  };
  appointmentForm?.addEventListener("submit", async (event) => {
    event.preventDefault();
    const values = Object.fromEntries(new FormData(appointmentForm).entries());
    const { data: id, error } = await supabase.rpc("create_appointment", {
      p_service_name: values.service, p_preferred_date: values.preferred_date,
      p_preferred_time: values.preferred_time, p_notes: values.notes || ""
    });
    if (error || !id) { showStatus(friendlyError(error || new Error("no-id")), "error"); return; }
    showStatus(message("booked"), "success");
    appointmentForm.reset();
    loadAppointments();
    const { data: sessionData } = await supabase.auth.getSession();
    const { data: profileRow } = await supabase.from("patient_profiles").select("mobile_number").maybeSingle();
    const { data: appointmentRow } = await supabase.from("appointments").select("price_fils").eq("id", id).maybeSingle();
    if (appointmentRow?.price_fils > 0) payViaMyFatoorah("appointment", id);
  });

  // Orders -------------------------------------------------------------------
  const orderList = $("[data-order-list]");
  const renderOrders = (rows) => {
    orderList.replaceChildren();
    if (!rows.length) {
      const empty = document.createElement("li");
      empty.className = "portal-empty";
      empty.textContent = document.documentElement.lang === "ar" ? "لا توجد طلبات بعد." : "No orders yet.";
      orderList.append(empty);
      return;
    }
    rows.forEach((row) => {
      const item = document.createElement("li");
      item.className = "order-item";
      const title = document.createElement("strong");
      title.textContent = `${row.product_name} × ${row.quantity}`;
      const total = document.createElement("span");
      total.className = "portal-price";
      total.textContent = filsToKwd(row.total_fils);
      const payBadge = document.createElement("span");
      payBadge.className = `portal-badge portal-badge-payment-${row.payment_status}`;
      payBadge.textContent = row.payment_status;
      item.append(title, total, payBadge);
      if (row.payment_status === "unpaid") {
        const pay = document.createElement("button");
        pay.type = "button";
        pay.className = "button button-primary pay-button";
        pay.textContent = document.documentElement.lang === "ar" ? "ادفع الآن" : "Pay now";
        pay.addEventListener("click", () => payViaMyFatoorah("order", row.id));
        item.append(pay);
      }
      orderList.append(item);
    });
  };
  const loadOrders = async () => {
    const { data, error } = await supabase.from("orders").select("*").order("created_at", { ascending: false });
    if (error) { showStatus(friendlyError(error), "error"); return; }
    renderOrders(data || []);
  };

  // Doctor shared-with-me view -------------------------------------------------
  const loadSharedWithMe = async () => {
    const { data: shareRows } = await supabase.from("profile_shares").select("patient_id, granted_at").eq("doctor_user_id", (await supabase.auth.getUser()).data.user.id).is("revoked_at", null);
    if (!shareRows?.length) return;
    // Doctors see patient names only; they open each shared record through the
    // same medical_records/documents policies.
    const sharedPanel = document.createElement("section");
    sharedPanel.className = "portal-panel";
    sharedPanel.dataset.panel = "shared";
    sharedPanel.innerHTML = `<h3>Shared patients</h3><ul class="share-list" data-shared-patients></ul>`;
    $(".portal-nav").append(Object.assign(document.createElement("button"), { type: "button", className: "portal-nav-link", dataset: { panelLink: "shared" }, textContent: "Shared patients" }));
    dashboard.append(sharedPanel);
    const patientsList = $("[data-shared-patients]", sharedPanel);
    for (const share of shareRows) {
      const { data: profileRow } = await supabase.from("patient_profiles").select("full_name, mobile_number").eq("user_id", share.patient_id).maybeSingle();
      const item = document.createElement("li");
      item.className = "share-item";
      const name = document.createElement("strong");
      name.textContent = profileRow?.full_name || "Patient";
      const open = document.createElement("button");
      open.type = "button";
      open.className = "button button-secondary";
      open.textContent = "View record";
      open.addEventListener("click", async () => {
        const { data: records } = await supabase.from("medical_records").select("*").eq("patient_id", share.patient_id);
        const { data: documents } = await supabase.from("medical_documents").select("id, label, file_name, file_size, created_at, storage_path").eq("patient_id", share.patient_id);
        const view = document.createElement("div");
        view.className = "shared-record-view";
        const recordHtml = (records || []).map((record) => `<li class="record-item"><strong>${record.title}</strong><small>${[record.kind, record.started_on, record.recorded_doctor].filter(Boolean).join(" · ")}</small></li>`).join("") || "<li class='portal-empty'>No history entries.</li>";
        const documentHtml = (documents || []).map((doc) => `<li class="document-item"><a href="#" data-doc-path="${doc.storage_path}">${doc.label || doc.file_name}</a><small>${(doc.file_size / 1024).toFixed(0)} KB</small></li>`).join("") || "<li class='portal-empty'>No documents.</li>";
        view.innerHTML = `<h4>History</h4><ul class="record-list">${recordHtml}</ul><h4>Documents</h4><ul class="document-list">${documentHtml}</ul>`;
        item.replaceWith(view);
        $$("a[data-doc-path]", view).forEach((link) => link.addEventListener("click", async (event) => {
          event.preventDefault();
          const { data: url } = await supabase.storage.from("medical-documents").createSignedUrl(link.dataset.docPath, 300);
          if (url) window.open(url.signedUrl, "_blank", "noopener");
        }));
      });
      item.append(name, open);
      patientsList.append(item);
    }
  };

  // Boot ----------------------------------------------------------------------
  const applyRole = (role) => {
    document.documentElement.dataset.portalRole = role;
    $("[data-portal-role]").textContent = role === "doctor" ? (document.documentElement.lang === "ar" ? "لوحة الطبيب" : "Doctor dashboard") : (document.documentElement.lang === "ar" ? "لوحة المريض" : "Patient dashboard");
    if (role === "doctor") {
      panels.profile.hidden = true;
      panels.history.hidden = true;
      panels.documents.hidden = true;
      panels.sharing.hidden = true;
      $("[data-panel-link='profile']").hidden = true;
      $("[data-panel-link='history']").hidden = true;
      $("[data-panel-link='documents']").hidden = true;
      $("[data-panel-link='sharing']").hidden = true;
    }
  };

  const loadDashboard = async () => {
    const role = await currentRole();
    if (!role) {
      authSection.hidden = false;
      dashboard.hidden = true;
      signoutButton.hidden = true;
      return;
    }
    authSection.hidden = true;
    dashboard.hidden = false;
    signoutButton.hidden = false;
    applyRole(role);
    showPanel(role === "doctor" ? "appointments" : "profile");
    if (role === "doctor") {
      loadAppointments();
      loadSharedWithMe();
    } else {
      loadProfile();
      loadRecords();
      loadDocuments();
      renderShares();
      loadAppointmentServices();
      loadAppointments();
      loadOrders();
    }
  };

  supabase.auth.onAuthStateChange((event) => {
    if (event === "SIGNED_OUT") { location.reload(); }
  });

  const yearNode = $("[data-year]");
  if (yearNode) yearNode.textContent = new Date().getFullYear();

  loadDashboard();
})();
