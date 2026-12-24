# Opération Ladoum

Un mini-jeu de Noël. Les rennes sont en grève : Ladoum, un mouton très fier, livre les cadeaux sur Dakar. À la fin de la tournée, chaque joueur ouvre sa boîte.

**Jouer :** https://zedexfasho.github.io/joyeux-noel/

## Les fichiers

| Fichier | Rôle |
|---|---|
| `index.html` | Le jeu complet : dessins, sons, moteur, envoi des résultats |
| `admin.html` | Le tableau de bord privé |
| `config.js` | L'URL Supabase et la clé publique, rien d'autre |
| `supabase.sql` | La table, les fonctions et les règles de sécurité |
| `preview.png` | L'image affichée par WhatsApp |

Aucun framework, aucun CDN, aucun fichier à compiler. Tout est dessiné et joué par le code.

## Essayer sans Supabase

Tant que `config.js` est vide, le jeu et l'admin tournent en **mode démo**. Les joueurs sont gardés dans une base simulée, dans le navigateur. Un double-clic sur `index.html` suffit pour jouer.

Pour voir le jeu et l'admin partager la même base simulée, passe par un petit serveur local :

```
python -m http.server 8000
```

puis ouvre `http://localhost:8000` et `http://localhost:8000/admin.html`.

## Installer Supabase

1. **Créer le projet.** Sur [supabase.com](https://supabase.com), *New project*. Choisis une région proche, par exemple Paris. Laisse *Data API* activé. Le mot de passe de la base ne sert pas au jeu : garde-le pour toi.
2. **Créer ton compte admin.** *Authentication > Users > Add user > Create new user*. Mets ton e-mail et un mot de passe long, et coche *Auto Confirm User*.
3. **Fermer les inscriptions.** *Authentication > Sign In / Providers* : désactive *Allow new users to sign up*, puis enregistre.
4. **Créer la table.** *SQL Editor > New query* : colle tout `supabase.sql`, puis *Run*.
5. **Te déclarer propriétaire.** Dans une nouvelle requête, avec ton e-mail :

   ```sql
   insert into prive.proprietaire (user_id)
   select id from auth.users where email = 'ton-email@exemple.com'
   on conflict (unique_ligne) do update set user_id = excluded.user_id
   returning user_id;
   ```

   Une ligne doit s'afficher. Sinon, l'e-mail ne correspond à aucun compte.
6. **Remplir `config.js`** avec la *Project URL* et la *Publishable key*. Le bouton *Connect*, en haut du projet, affiche les deux. La clé se trouve aussi dans *Settings > API Keys*.

> N'utilise jamais une clé `sb_secret_…` ou `service_role`. Le jeu et l'admin refusent de l'utiliser, mais une clé secrète publiée doit être révoquée tout de suite.

Le *Security Advisor* de Supabase peut signaler que des fonctions `security definer` sont appelables par `anon`. C'est voulu pour les trois fonctions du jeu : ce sont ses seules portes d'entrée.

## Ce qui est enregistré

Une ligne par joueur et par appareil : identifiant aléatoire, prénom, meilleur score de la partie de 45 secondes, statut, heure d'inscription et heure d'ouverture. Ni adresse IP, ni position, ni téléphone, ni traqueur.

- Le statut avance dans l'ordre `inscrit`, `partie_finie`, `cadeau_ouvert`, et ne recule jamais.
- Le score gardé est le meilleur : une partie moins bonne ne le fait pas baisser.
- Un joueur supprimé dans l'admin revient dans la liste s'il refait une partie sur le même appareil.
- Le record du mode « Sans fin » reste sur l'appareil du joueur.
- Sans réseau, le jeu continue. L'envoi repart tout seul au retour de la connexion, ou à la prochaine visite. L'heure d'ouverture affichée est alors celle de l'envoi.

## Sécurité

- RLS est activé. Un visiteur anonyme n'a aucun droit direct sur la table.
- Le jeu écrit seulement par `inscrire_joueur`, `finir_partie` et `ouvrir_cadeau`, qui vérifient le prénom, le score et l'ordre des statuts.
- La lecture et la suppression sont réservées à l'identifiant déclaré dans `prive.proprietaire`. Un autre compte connecté voit une liste vide.
- Personne ne peut modifier une ligne directement, même le propriétaire.
- Limites : 40 inscriptions par minute, 500 par heure, 3000 joueurs au total. Elles se règlent en haut de `inscrire_joueur`.
- L'adresse de `admin.html` n'est pas secrète, puisque le dépôt est public. La protection vient du mot de passe et de RLS.

Le score est calculé dans le navigateur : un joueur bricoleur peut donc tricher sur son propre score, dans la limite de 9999.

## Crédits

Dessins, mélodie et textes originaux. Police [Lilita One](https://fonts.google.com/specimen/Lilita+One) de Juan Montoreano, licence SIL Open Font 1.1, intégrée dans les pages.

Fait avec ❤️ à Dakar par ZedEx.
