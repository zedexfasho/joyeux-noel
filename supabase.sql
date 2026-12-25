-- =====================================================================
--  Joyeux Noël – Opération Ladoum
--  Base de données Supabase : table, fonctions et règles de sécurité.
--
--  À exécuter en entier dans Supabase > SQL Editor > New query > Run.
--  Le script peut être relancé sans danger : il n'efface aucune donnée.
--
--  Après ce script, une seule petite requête reste à faire pour déclarer
--  TON compte comme propriétaire. Elle est tout en bas de ce fichier.
-- =====================================================================

begin;

-- ---------------------------------------------------------------------
-- 1. La table des cadeaux
--    Rien d'autre n'est collecté : ni IP, ni position, ni téléphone.
-- ---------------------------------------------------------------------
create table if not exists public.cadeaux (
  id        uuid        primary key,
  prenom    text        not null,
  score     integer     not null default 0,
  statut    text        not null default 'inscrit',
  cree_le   timestamptz not null default now(),
  ouvert_le timestamptz,

  constraint cadeaux_prenom_longueur check (char_length(prenom) between 2 and 30),
  constraint cadeaux_score_bornes    check (score between 0 and 99999),
  constraint cadeaux_statut_connu    check (statut in ('inscrit', 'partie_finie', 'cadeau_ouvert')),
  constraint cadeaux_ouvert_coherent check ((statut = 'cadeau_ouvert') = (ouvert_le is not null))
);

-- Met à jour la limite de score si la table existait déjà.
alter table public.cadeaux drop constraint if exists cadeaux_score_bornes;
alter table public.cadeaux add  constraint cadeaux_score_bornes check (score between 0 and 99999);

create index if not exists cadeaux_cree_le_idx on public.cadeaux (cree_le desc);

-- ---------------------------------------------------------------------
-- 2. Le schéma privé : invisible depuis l'API de Supabase
-- ---------------------------------------------------------------------
create schema if not exists prive;
revoke all on schema prive from public, anon, authenticated;

-- Une seule ligne possible : un seul propriétaire.
create table if not exists prive.proprietaire (
  unique_ligne boolean primary key default true check (unique_ligne),
  user_id      uuid    not null references auth.users (id) on delete cascade
);
alter table prive.proprietaire enable row level security;
revoke all on prive.proprietaire from public, anon, authenticated;

-- Vrai uniquement pour l'identifiant déclaré dans prive.proprietaire.
create or replace function prive.est_proprietaire()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from prive.proprietaire p
    where p.user_id = (select auth.uid())
  );
$$;

revoke all on function prive.est_proprietaire() from public, anon, authenticated;
grant usage   on schema   prive                    to authenticated;
grant execute on function prive.est_proprietaire() to authenticated;

-- ---------------------------------------------------------------------
-- 3. Sécurité de la table (RLS)
--    - visiteur anonyme : aucun droit direct, sur aucune opération ;
--    - compte connecté  : lecture et suppression, filtrées par RLS,
--      donc zéro ligne visible sauf pour le propriétaire ;
--    - personne ne peut insérer ni modifier directement.
-- ---------------------------------------------------------------------
alter table public.cadeaux enable row level security;

revoke all on public.cadeaux from public, anon, authenticated;
grant select, delete on public.cadeaux to authenticated;

drop policy if exists "Lecture reservee au proprietaire"     on public.cadeaux;
drop policy if exists "Suppression reservee au proprietaire" on public.cadeaux;

create policy "Lecture reservee au proprietaire"
  on public.cadeaux for select
  to authenticated
  using ((select prive.est_proprietaire()));

create policy "Suppression reservee au proprietaire"
  on public.cadeaux for delete
  to authenticated
  using ((select prive.est_proprietaire()));

-- ---------------------------------------------------------------------
-- 4. Les trois seules portes d'entrée du jeu
--    Les codes PTxxx deviennent des codes HTTP côté API :
--    PT422 donnée refusée, PT404 joueur inconnu, PT409 mauvais ordre,
--    PT429 trop d'inscriptions, PT503 carnet plein.
-- ---------------------------------------------------------------------

-- 4a. Étape 1 : le prénom. Rappeler la fonction avec le même id ne crée
--     pas de doublon et ne change rien : elle rend le statut actuel.
create or replace function public.inscrire_joueur(p_id uuid, p_prenom text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  c_max_lignes  constant integer := 3000;  -- plafond global de joueurs
  c_max_minute  constant integer := 40;    -- inscriptions par minute
  c_max_heure   constant integer := 500;   -- inscriptions par heure
  v_prenom text;
  v_statut text;
  v_minute integer;
  v_heure  integer;
begin
  if p_id is null or p_prenom is null or char_length(p_prenom) > 200 then
    raise exception 'Prénom ou identifiant invalide' using errcode = 'PT422';
  end if;

  -- Déjà inscrit ? On ne touche à rien.
  select c.statut into v_statut from public.cadeaux c where c.id = p_id;
  if found then
    return v_statut;
  end if;

  v_prenom := btrim(regexp_replace(p_prenom, '\s+', ' ', 'g'));

  if char_length(v_prenom) not between 2 and 30
     -- caractères de contrôle, balises et symboles de code
     or v_prenom ~ '[[:cntrl:]<>{}\[\]()/\\=;:"`$&%#*+|~^_@!?]'
     -- caractères invisibles ou qui inversent le sens du texte
     or v_prenom ~ '[\u200B-\u200F\u2028-\u202E\u2060-\u206F\uFEFF\u115F\u1160\u3164\uFFA0]'
  then
    raise exception 'Prénom invalide' using errcode = 'PT422';
  end if;

  -- Une inscription à la fois : les compteurs ci-dessous restent justes.
  perform pg_catalog.pg_advisory_xact_lock(20261225);

  if (select count(*) from public.cadeaux) >= c_max_lignes then
    raise exception 'Le carnet de Ladoum est plein' using errcode = 'PT503';
  end if;

  select count(*) filter (where c.cree_le > now() - interval '1 minute'), count(*)
    into v_minute, v_heure
    from public.cadeaux c
   where c.cree_le > now() - interval '1 hour';

  if v_minute >= c_max_minute or v_heure >= c_max_heure then
    raise exception 'Trop d''inscriptions, réessaie dans un instant' using errcode = 'PT429';
  end if;

  insert into public.cadeaux (id, prenom)
  values (p_id, v_prenom)
  on conflict (id) do nothing;

  select c.statut into v_statut from public.cadeaux c where c.id = p_id;
  return v_statut;
end;
$$;

-- 4b. Étape 2 : la partie est finie. Garde le meilleur score.
--     Un cadeau déjà ouvert reste ouvert.
create or replace function public.finir_partie(p_id uuid, p_score integer)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_statut text;
begin
  if p_id is null or p_score is null or p_score not between 0 and 99999 then
    raise exception 'Score invalide' using errcode = 'PT422';
  end if;

  update public.cadeaux c
     set score  = greatest(c.score, p_score),
         statut = case when c.statut = 'inscrit' then 'partie_finie' else c.statut end
   where c.id = p_id
     and (c.statut = 'inscrit' or p_score > c.score);

  select c.statut into v_statut from public.cadeaux c where c.id = p_id;
  if v_statut is null then
    raise exception 'Joueur inconnu' using errcode = 'PT404';
  end if;
  return v_statut;
end;
$$;

-- 4c. Étape 3 : la boîte est ouverte. Refusé si la partie n'est pas finie.
--     L'heure d'ouverture est celle du serveur et ne change plus ensuite.
create or replace function public.ouvrir_cadeau(p_id uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_statut text;
begin
  if p_id is null then
    raise exception 'Identifiant invalide' using errcode = 'PT422';
  end if;

  update public.cadeaux c
     set statut = 'cadeau_ouvert', ouvert_le = now()
   where c.id = p_id
     and c.statut = 'partie_finie';

  select c.statut into v_statut from public.cadeaux c where c.id = p_id;
  if v_statut is null then
    raise exception 'Joueur inconnu' using errcode = 'PT404';
  elsif v_statut <> 'cadeau_ouvert' then
    raise exception 'La partie n''est pas finie' using errcode = 'PT409';
  end if;
  return v_statut;
end;
$$;

-- 4d. Pour l'admin : dit si le compte connecté est bien le propriétaire,
--     afin d'afficher un message clair au lieu d'une liste vide.
create or replace function public.suis_je_proprietaire()
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$
  select prive.est_proprietaire();
$$;

-- ---------------------------------------------------------------------
-- 5. Qui peut appeler quoi
-- ---------------------------------------------------------------------
revoke all on function public.inscrire_joueur(uuid, text)  from public, anon, authenticated;
revoke all on function public.finir_partie(uuid, integer)  from public, anon, authenticated;
revoke all on function public.ouvrir_cadeau(uuid)          from public, anon, authenticated;
revoke all on function public.suis_je_proprietaire()       from public, anon, authenticated;

grant execute on function public.inscrire_joueur(uuid, text)  to anon, authenticated;
grant execute on function public.finir_partie(uuid, integer)  to anon, authenticated;
grant execute on function public.ouvrir_cadeau(uuid)          to anon, authenticated;
grant execute on function public.suis_je_proprietaire()       to authenticated;

commit;

-- Demande à l'API de relire la structure tout de suite.
notify pgrst, 'reload schema';

-- =====================================================================
--  DERNIÈRE ÉTAPE, à lancer À PART, une fois ton compte créé dans
--  Authentication > Users. Copie les lignes dans une nouvelle requête,
--  enlève les « -- » du début et mets ton e-mail à la place de l'exemple.
--  N'enregistre jamais ton vrai e-mail dans ce fichier : il est public.
--
--  insert into prive.proprietaire (user_id)
--  select id from auth.users where email = 'ton-email@exemple.com'
--  on conflict (unique_ligne) do update set user_id = excluded.user_id
--  returning user_id;
--
--  Résultat attendu : une ligne avec ton identifiant. Si aucune ligne ne
--  s'affiche, l'e-mail ne correspond à aucun compte.
-- =====================================================================
