-- Only published clips have a row in public.clips. Count likes and comments
-- independently so replies and likes never multiply one another.
create function lulu_browse.clip_counts() returns jsonb
language sql stable security definer set search_path = '' as $$
    with likes as (
        select target_id, count(*) as total from public.likes group by target_id
    ), comments as (
        select clip_id, count(*) as total from public.comments group by clip_id
    )
    select coalesce(jsonb_agg(jsonb_build_object(
        'id', c.id,
        'likes', coalesce(l.total, 0) + coalesce((b.metrics->>'likes')::integer, 0),
        'comments', coalesce(m.total, 0)
    ) order by c.id), '[]'::jsonb)
    from public.clips c
    left join likes l on l.target_id = c.id
    left join comments m on m.clip_id = c.id
    left join private.editorial_display_baselines b on b.kind = 'clip' and b.target_id = c.id;
$$;
revoke all on function lulu_browse.clip_counts() from public, anon, authenticated;
grant execute on function lulu_browse.clip_counts() to anon;

-- Keep the existing catalog shape and the current public RPC privileges.
create or replace function public.travel_public_catalog() returns jsonb
language sql stable security invoker set search_path = '' as $$
    select lulu_browse.catalog() || jsonb_build_object('clip_counts', lulu_browse.clip_counts());
$$;
