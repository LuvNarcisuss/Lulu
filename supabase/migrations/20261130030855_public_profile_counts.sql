-- Publish totals alongside the existing works and profiles. Relationship rows
-- and the private baseline table remain outside the public catalog.
create function lulu_browse.profile_and_guide_counts() returns jsonb
language sql stable security definer set search_path = '' as $$
    with outgoing as (
        select owner_id, count(*) as total from public.follows group by owner_id
    ), incoming as (
        select target_id, count(*) as total from public.follows group by target_id
    ), editorial_profiles as (
        select b.target_id, b.metrics
        from private.editorial_display_baselines b
        join public.profiles p on p.id = b.target_id
        where b.kind = 'profile' and p.user_id is null and p.data->>'is_editorial' = 'true'
    ), profile_counts as (
        select p.id,
               coalesce(o.total, 0) + coalesce((b.metrics->>'following')::integer, 0) as following,
               coalesce(i.total, 0) + coalesce((b.metrics->>'followers')::integer, 0) as followers
        from lulu_browse.publishers p
        left join outgoing o on o.owner_id = p.id
        left join incoming i on i.target_id = p.id
        left join editorial_profiles b on b.target_id = p.id
    ), guide_counts as (
        -- Guides currently have no like action. Use the existing editorial total.
        select g.guide_id as id, coalesce((b.metrics->>'likes')::integer, 0) as likes
        from public.guide_offers g
        left join private.editorial_display_baselines b on b.kind = 'guide' and b.target_id = g.guide_id
        where g.status = 'published'
    )
    select jsonb_build_object(
        'profile_counts', (select coalesce(jsonb_agg(to_jsonb(p) order by p.id), '[]'::jsonb) from profile_counts p),
        'guide_counts', (select coalesce(jsonb_agg(to_jsonb(g) order by g.id), '[]'::jsonb) from guide_counts g)
    );
$$;
revoke all on function lulu_browse.profile_and_guide_counts() from public, anon, authenticated;
grant execute on function lulu_browse.profile_and_guide_counts() to anon;

create or replace function public.travel_public_catalog() returns jsonb
language sql stable security invoker set search_path = '' as $$
    select lulu_browse.catalog()
        || jsonb_build_object('clip_counts', lulu_browse.clip_counts())
        || lulu_browse.profile_and_guide_counts();
$$;
