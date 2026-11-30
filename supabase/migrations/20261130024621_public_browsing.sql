-- Keep the public API independent of the authenticated, account-wide snapshot.
create schema lulu_browse;
revoke all on schema lulu_browse from public, anon, authenticated;
grant usage on schema lulu_browse to anon;

create view lulu_browse.publishers with (security_invoker = true) as
select p.id, f.display_name, f.bio, f.avatar_path, f.avatar_credit,
       f.avatar_is_illustrative, f.is_editorial, f.source_url
from public.profiles p
cross join lateral jsonb_to_record(p.data) as f(
    display_name text, bio text, avatar_path text, avatar_credit text,
    avatar_is_illustrative boolean, is_editorial boolean, source_url text
)
where (p.user_id is null and f.is_editorial)
   or exists (select 1 from public.clips c where c.publisher_id = p.id)
   or exists (
       select 1 from public.guide_offers o where o.status = 'published' and o.author_id = p.id
   );
revoke all on lulu_browse.publishers from public, anon, authenticated;

-- The only definer functions live outside the exposed API schema. They have
-- fixed queries and return only explicitly projected, published content.
create function lulu_browse.catalog() returns jsonb
language sql stable security definer set search_path = '' as $$
    with clips as (
        -- Publication creates a clips row. Pending member uploads live separately in submissions.
        select c.id, c.place_id, c.publisher_id, f.*
        from public.clips c
        cross join lateral jsonb_to_record(c.data) as f(
            title text, caption text, category text, video_path text, cover_path text,
            duration numeric, feed_rank integer, author text, source_url text, retained_community boolean
        )
    ), places as (
        select p.id, f.*
        from public.places p
        cross join lateral jsonb_to_record(p.data) as f(
            name text, city text, country text, region text, category text,
            latitude numeric, longitude numeric, photo_path text, summary text,
            best_time text, practical_tip text, source_url text
        )
    ), offers as (
        select guide_id, place_id, author_id, title, preview, price_coins, status, retained_community
        from public.guide_offers where status = 'published'
    ), guides as (
        select g.id, g.place_id, f.title, f.intro, f.reading_minutes, f.source_name, f.source_url,
               (
                   select coalesce(jsonb_agg(jsonb_build_object(
                       'title', section->>'title', 'body', section->>'body'
                   ) order by n), '[]'::jsonb)
                   from jsonb_array_elements(f.sections) with ordinality as s(section, n)
               ) as sections
        from offers o
        join public.guides g on g.id = o.guide_id and g.place_id = o.place_id
        cross join lateral jsonb_to_record(g.data) as f(
            title text, intro text, reading_minutes integer, source_name text, source_url text, sections jsonb
        )
        where o.price_coins = 0
    )
    select jsonb_build_object(
        'clips', (select coalesce(jsonb_agg(to_jsonb(c) order by c.id), '[]'::jsonb) from clips c),
        'places', (select coalesce(jsonb_agg(to_jsonb(p) order by p.id), '[]'::jsonb) from places p),
        'offers', (select coalesce(jsonb_agg(to_jsonb(o) order by o.guide_id), '[]'::jsonb) from offers o),
        'guides', (select coalesce(jsonb_agg(to_jsonb(g) order by g.id), '[]'::jsonb) from guides g),
        'profiles', (select coalesce(jsonb_agg(to_jsonb(p) order by p.id), '[]'::jsonb) from lulu_browse.publishers p)
    );
$$;
revoke all on function lulu_browse.catalog() from public, anon, authenticated;
grant execute on function lulu_browse.catalog() to anon;

create function public.travel_public_catalog() returns jsonb
language sql stable security invoker set search_path = '' as $$
    select lulu_browse.catalog();
$$;
revoke all on function public.travel_public_catalog() from public, anon, authenticated;
grant execute on function public.travel_public_catalog() to anon;

-- Support already-published member and retained community media stored in the
-- private bucket. Checking an exact published reference also excludes drafts and chat attachments.
create function lulu_browse.has_published_upload(object_name text) returns boolean
language sql stable security definer set search_path = '' as $$
    select exists (
        select 1 from public.clips c
        where 'uploads/' || object_name in (c.data->>'video_path', c.data->>'cover_path')
    ) or exists (
        select 1 from lulu_browse.publishers p where p.avatar_path = 'uploads/' || object_name
    );
$$;
revoke all on function lulu_browse.has_published_upload(text) from public, anon, authenticated;
grant execute on function lulu_browse.has_published_upload(text) to anon;

create policy sign_published_upload on storage.objects for select to anon
using (
    bucket_id = 'uploads'
    and (select storage.allow_only_operation('storage.object.sign'))
    and lulu_browse.has_published_upload(name)
);
