-- ═══════════════════════════════════════════════════════════════════════
-- تقييم التجربة — نجوم وملاحظة بعد نتيجة الامتحان
-- ───────────────────────────────────────────────────────────────────────
-- Supabase → SQL Editor → New query → الصق الملف كلّه → Run.
--
-- يُنشئ جدولاً واحداً وثلاث دوال. لا يمسّ الأسئلة ولا الحسابات ولا
-- المحاولات، ولا يغيّر شيئاً مما هو قائم.
--
-- الجدول صفٌّ واحد لكل مستخدم: مفتاحه الأوّلي user_id نفسه. فالتقييم
-- واحدٌ لكل طالب، وإن أعاده حلّ الجديد محلّ القديم — وهذا هو المطلوب،
-- فلا يرفع المعدّلَ شخصٌ واحد بعشرين تقييماً.
--
-- و RLS مفعّلة بلا سياسات، تماماً كجدول questions: لا أحد يصل إلى
-- الجدول من المتصفّح مباشرةً، وكل شيء يمرّ عبر الدوال أدناه.
-- ═══════════════════════════════════════════════════════════════════════


-- ── ١ ─ الجدول ────────────────────────────────────────────────────────

create table if not exists public.feedback (
  user_id    uuid primary key references auth.users(id) on delete cascade,
  rating     smallint not null check (rating between 1 and 5),
  note       text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table public.feedback enable row level security;

-- للوحة الإدارة: أحدث الملاحظات أولاً.
create index if not exists idx_feedback_updated
  on public.feedback (updated_at desc);


-- ── ٢ ─ إرسال التقييم أو تعديله ───────────────────────────────────────
-- يقرأ هوية المرسِل من auth.uid()، فلا يستطيع أحد أن يقيّم باسم غيره
-- مهما أرسل من المتصفّح. والملاحظة تُشذّب وتُقصّ عند ألف حرف.

create or replace function public.submit_feedback(p_rating int, p_note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid  uuid := auth.uid();
  v_note text;
begin
  if v_uid is null then
    return jsonb_build_object('error', 'unauthorized');
  end if;
  if p_rating is null or p_rating < 1 or p_rating > 5 then
    return jsonb_build_object('error', 'bad_rating');
  end if;

  v_note := nullif(btrim(coalesce(p_note, '')), '');
  if v_note is not null then
    v_note := left(v_note, 1000);
  end if;

  insert into public.feedback (user_id, rating, note)
  values (v_uid, p_rating, v_note)
  on conflict (user_id) do update
    set rating     = excluded.rating,
        note       = excluded.note,
        updated_at = now();

  return jsonb_build_object('ok', true, 'rating', p_rating, 'note', v_note);
end
$$;


-- ── ٣ ─ تقييمي أنا ────────────────────────────────────────────────────
-- تحتاجه الواجهة لتعرض «تقييمك: ★★★★☆ — عدّل» بدل أن تسأل من جديد.

create or replace function public.my_feedback()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_r   smallint;
  v_n   text;
begin
  if v_uid is null then
    return jsonb_build_object('error', 'unauthorized');
  end if;

  select rating, note into v_r, v_n
  from public.feedback
  where user_id = v_uid;

  return jsonb_build_object('rating', v_r, 'note', v_n);
end
$$;


-- ── ٤ ─ ما يراه المشرف ────────────────────────────────────────────────
-- المعدّل والعدد وتوزيع النجوم وأحدث الملاحظات. لا بريد ولا معرّف
-- مستخدم في الجواب: الملاحظة ودرجتها وتاريخها لا غير.

create or replace function public.admin_feedback_stats(p_limit int default 20)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_lim int := greatest(1, least(coalesce(p_limit, 20), 100));
begin
  if not public.is_admin() then
    return jsonb_build_object('error', 'forbidden');
  end if;

  return jsonb_build_object(
    'count',       (select count(*) from public.feedback),
    'avg',         (select round(avg(rating)::numeric, 2) from public.feedback),
    'notes_count', (select count(*) from public.feedback where note is not null),
    'dist',        (select jsonb_object_agg(g.r::text, coalesce(c.n, 0))
                      from generate_series(1, 5) as g(r)
                      left join (select rating, count(*) as n
                                   from public.feedback group by rating) as c
                        on c.rating = g.r),
    'recent',      (select coalesce(jsonb_agg(
                              jsonb_build_object('rating', x.rating,
                                                 'note',   x.note,
                                                 'at',     x.updated_at)
                              order by x.updated_at desc), '[]'::jsonb)
                      from (select rating, note, updated_at
                              from public.feedback
                             where note is not null
                             order by updated_at desc
                             limit v_lim) as x)
  );
end
$$;


-- ── ٥ ─ الصلاحيات ─────────────────────────────────────────────────────
-- الدوال الثلاث للمسجّلين فقط، وحارس is_admin() داخل الثالثة هو الذي
-- يمنع الطالب من رؤية تقييمات غيره.

revoke all on function public.submit_feedback(int, text)   from public;
revoke all on function public.my_feedback()                from public;
revoke all on function public.admin_feedback_stats(int)    from public;

grant execute on function public.submit_feedback(int, text) to authenticated;
grant execute on function public.my_feedback()              to authenticated;
grant execute on function public.admin_feedback_stats(int)  to authenticated;


-- ── ٦ ─ تجربة ─────────────────────────────────────────────────────────
-- في SQL Editor أنت postgres لا المشرف، فالجواب هنا forbidden — وهذا
-- هو الصحيح: الحارس يعمل. والأرقام تظهر في /admin بعد دخولك ببريد
-- المشرف.

select jsonb_pretty(public.admin_feedback_stats()) as "النتيجة";

-- ═══════════════════════════════════════════════════════════════════════
