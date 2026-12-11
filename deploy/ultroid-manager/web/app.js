(() => {
  'use strict';

  const tg = window.Telegram?.WebApp;
  const state = { initData: tg?.initData || '', profile: null, page: 1, betaEnabled: false };
  const $ = (id) => document.getElementById(id);
  const statusText = { beta: 'تست رایگان فعال', active: 'فعال', expired: 'منقضی', revoked: 'لغو شده', pending: 'در انتظار' };
  let toastTimer;

  if (tg) {
    tg.ready();
    tg.expand();
    try { tg.setHeaderColor('#111827'); } catch (_) { /* Optional Telegram client feature. */ }
    try { tg.setBackgroundColor('#080d18'); } catch (_) { /* Optional Telegram client feature. */ }
  }

  function toast(message, error = false) {
    const node = $('toast');
    node.textContent = message;
    node.classList.toggle('error', error);
    node.classList.add('show');
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => node.classList.remove('show'), 3300);
  }

  async function api(path, method = 'GET', body = undefined) {
    const headers = { 'X-Telegram-Init-Data': state.initData };
    if (body !== undefined) headers['Content-Type'] = 'application/json';
    const response = await fetch(path, {
      method,
      headers,
      body: body === undefined ? undefined : JSON.stringify(body),
      credentials: 'same-origin',
      cache: 'no-store',
    });
    const data = await response.json().catch(() => ({}));
    if (!response.ok) {
      const error = new Error(data.message || data.error || `HTTP ${response.status}`);
      error.status = response.status;
      throw error;
    }
    return data;
  }

  function formatDate(value) {
    if (!value) return 'بدون انقضا';
    const normalized = /(?:Z|[+-]\d{2}:?\d{2})$/i.test(value) ? value : `${value}Z`;
    const date = new Date(normalized);
    if (Number.isNaN(date.getTime())) return value;
    try {
      return new Intl.DateTimeFormat('fa-IR', { year: 'numeric', month: 'short', day: 'numeric' }).format(date);
    } catch (_) {
      return date.toLocaleDateString();
    }
  }

  function renderMe(data) {
    state.profile = data;
    state.betaEnabled = data.beta_enabled;
    const user = data.user;
    const displayName = user.first_name || (user.username ? `@${user.username}` : `کاربر ${user.id}`);
    $('profile-name').textContent = displayName;
    $('avatar').textContent = Array.from(displayName)[0] || 'U';
    const subscription = data.subscription;
    const status = subscription?.status || 'none';
    const pill = $('status-pill');
    pill.className = `status-pill ${status}`;
    pill.textContent = statusText[status] || 'بدون اشتراک';
    $('plan-value').textContent = subscription
      ? (subscription.status === 'beta' || subscription.plan === 'free-beta' ? 'تست رایگان' : subscription.plan)
      : 'ندارد';
    $('expiry-value').textContent = subscription?.expires_at ? formatDate(subscription.expires_at) : (subscription ? 'بدون انقضا' : '—');
    $('expiry-foot').textContent = subscription ? (subscription.expires_at ? 'تاریخ پایان دسترسی' : 'دسترسی بدون انقضا') : 'برای شروع، تست رایگان را فعال کن';
    $('trial-button').disabled = Boolean(subscription) || !data.beta_enabled;
    $('trial-button').textContent = subscription
      ? (['active', 'beta'].includes(subscription.status) ? '✓ دسترسی فعال است' : 'تست رایگان قبلاً استفاده شده')
      : (data.beta_enabled ? '🎁 شروع تست رایگان' : 'ثبت‌نام تست بسته است');

    if (data.is_admin) {
      $('admin-panel').classList.remove('hidden');
      $('beta-toggle').textContent = data.beta_enabled ? 'بستن ثبت‌نام تست' : 'بازکردن ثبت‌نام تست';
      $('beta-toggle').classList.toggle('danger', data.beta_enabled);
    } else {
      $('admin-panel').classList.add('hidden');
    }
  }

  async function loadMe() {
    if (!state.initData) {
      $('loading').classList.add('hidden');
      $('auth-error').classList.remove('hidden');
      return;
    }
    $('loading').classList.remove('hidden');
    $('auth-error').classList.add('hidden');
    try {
      const data = await api('/api/me');
      renderMe(data);
      $('app-content').classList.remove('hidden');
      if (data.is_admin) await loadAdmin();
    } catch (error) {
      $('app-content').classList.add('hidden');
      $('auth-error').classList.remove('hidden');
      if (error.status === 401) toast('اطلاعات احراز هویت تلگرام معتبر نیست؛ پنل را دوباره از ربات باز کن.', true);
      else toast('ارتباط با سرور برقرار نشد.', true);
    } finally {
      $('loading').classList.add('hidden');
    }
  }

  async function loadAdmin() {
    try {
      const [summary, users] = await Promise.all([
        api('/api/admin/summary'),
        api(`/api/admin/users?page=${state.page}`),
      ]);
      const stats = summary.stats;
      $('stat-users').textContent = stats.users ?? 0;
      $('stat-active').textContent = stats.active ?? 0;
      $('stat-beta').textContent = stats.beta ?? 0;
      $('stat-inactive').textContent = (stats.expired ?? 0) + (stats.revoked ?? 0);
      state.betaEnabled = summary.beta_enabled;
      $('beta-toggle').textContent = summary.beta_enabled ? 'بستن ثبت‌نام تست' : 'بازکردن ثبت‌نام تست';
      $('beta-toggle').classList.toggle('danger', summary.beta_enabled);
      renderUsers(users.users || []);
      $('page-label').textContent = new Intl.NumberFormat('fa-IR').format(state.page);
      $('page-prev').disabled = state.page <= 1;
      $('page-next').disabled = users.users.length < 15;
    } catch (error) {
      if (error.status === 401) return;
      toast('بارگذاری ابزارهای مدیریت ناموفق بود.', true);
    }
  }

  function renderUsers(users) {
    const list = $('user-list');
    if (!users.length) {
      list.innerHTML = '<p class="muted">در این صفحه کاربری وجود ندارد.</p>';
      return;
    }
    list.replaceChildren(...users.map((user) => {
      const row = document.createElement('article');
      row.className = 'user-row';
      const initial = document.createElement('span');
      initial.className = 'user-avatar';
      initial.textContent = Array.from(user.first_name || user.username || String(user.user_id))[0] || 'U';
      const main = document.createElement('div');
      main.className = 'user-main';
      const title = document.createElement('strong');
      title.textContent = user.first_name || (user.username ? `@${user.username}` : `کاربر ${user.user_id}`);
      const id = document.createElement('span');
      id.textContent = `آیدی ${user.user_id}`;
      main.append(title, id);
      const stateBox = document.createElement('div');
      stateBox.className = 'user-state';
      const status = document.createElement('strong');
      status.textContent = statusText[user.status] || 'بدون اشتراک';
      const expiry = document.createElement('span');
      expiry.textContent = user.expires_at ? formatDate(user.expires_at) : '—';
      stateBox.append(status, expiry);
      row.append(initial, main, stateBox);
      return row;
    }));
  }

  async function submit(path, payload, button, success) {
    button.disabled = true;
    try {
      const result = await api(path, 'POST', payload);
      toast(result.message || success);
      await loadMe();
    } catch (error) {
      if (error.status === 409 && error.message) toast(error.message, true);
      else if (error.status === 403) toast('این عملیات فقط برای مدیر سامانه مجاز است.', true);
      else if (error.message === 'subscription_not_found') toast('اشتراک فعالی برای این کاربر پیدا نشد.', true);
      else toast('عملیات انجام نشد؛ ورودی را بررسی و دوباره تلاش کن.', true);
    } finally {
      if (button.id === 'trial-button') {
        const subscription = state.profile?.subscription;
        button.disabled = Boolean(subscription) || !state.profile?.beta_enabled;
      } else {
        button.disabled = false;
      }
    }
  }

  $('trial-button').addEventListener('click', (event) => {
    submit('/api/trial', {}, event.currentTarget, 'درخواست تست ثبت شد.');
  });
  $('status-button').addEventListener('click', loadMe);
  $('refresh-button').addEventListener('click', loadMe);

  $('beta-toggle').addEventListener('click', (event) => {
    submit('/api/admin/beta', { enabled: !state.betaEnabled }, event.currentTarget, 'وضعیت ثبت‌نام تست تغییر کرد.');
  });

  $('grant-form').addEventListener('submit', (event) => {
    event.preventDefault();
    const form = new FormData(event.currentTarget);
    const payload = { user_id: Number(form.get('user_id')), days: Number(form.get('days')) };
    if (!Number.isSafeInteger(payload.user_id) || !Number.isSafeInteger(payload.days)) return toast('آیدی و تعداد روز معتبر نیست.', true);
    submit('/api/admin/grant', payload, event.currentTarget.querySelector('button[type="submit"]'), 'دسترسی فعال شد.');
    event.currentTarget.reset();
  });

  $('revoke-form').addEventListener('submit', (event) => {
    event.preventDefault();
    const form = new FormData(event.currentTarget);
    const payload = { user_id: Number(form.get('user_id')) };
    if (!Number.isSafeInteger(payload.user_id)) return toast('آیدی کاربر معتبر نیست.', true);
    if (!window.confirm(`دسترسی کاربر ${payload.user_id} لغو شود؟`)) return;
    submit('/api/admin/revoke', payload, event.currentTarget.querySelector('button[type="submit"]'), 'دسترسی لغو شد.');
    event.currentTarget.reset();
  });

  $('page-prev').addEventListener('click', () => { if (state.page > 1) { state.page -= 1; loadAdmin(); } });
  $('page-next').addEventListener('click', () => { state.page += 1; loadAdmin(); });

  loadMe();
})();
