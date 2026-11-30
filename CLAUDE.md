# Booster ciné

Jeu web mobile (français) : on ouvre des boosters de 5 cartes « films » et on remplit sa Vidéothèque.
Tout le jeu tient dans un seul fichier, `index.html` (HTML + CSS + JS vanilla, aucun build).
Déployé sur Vercel depuis ce dépôt GitHub (branche `main`).
**Le code v53 fait foi** : en cas de doute entre une description et `index.html`, c'est le code qui a raison.

## État actuel du jeu (v53, tout en localStorage, à migrer vers Supabase)

### Catalogue et tirage
- 30 000 films classés par `vote_count` TMDB décroissant (`/discover/movie?sort_by=vote_count.desc`, 20 films/page, 1 500 pages).
  TMDB limite `/discover` à 500 pages : le code découpe en 3 segments avec `vote_count.lte`
  (seuil = votes du dernier film du segment précédent).
- Raretés et probabilités (`TIERS`) :

  | id          | Libellé          | Rangs           | Proba   |
  |-------------|------------------|-----------------|---------|
  | `ultra`     | Ultra-légendaire | 1 – 15          | 0,05 %  |
  | `legendary` | Légendaire       | 16 – 300        | 0,5 %   |
  | `epic`      | Épique           | 301 – 1 800     | 2,5 %   |
  | `rare`      | Rare             | 1 801 – 6 000   | 9 %     |
  | `uncommon`  | Peu commune      | 6 001 – 15 000  | 28 %    |
  | `common`    | Commune          | 15 001 – 30 000 | 59,95 % |

- Booster = 5 cartes, la 5e jamais Commune, pas de doublon dans un booster, triées pour révéler la plus rare en dernier.
- Mode démo (cotes élevées `DEMO_P`, cartes non ajoutées à la collection) : doit devenir **réservé à l'admin**.

### Économie (à rendre 100 % serveur)
- Boosters gratuits : 6 max, 6 à la 1re connexion, +1 toutes les 4 h ; timer en pause quand c'est plein ;
  horodaté (`energy = {n, t}`).
- Sans booster gratuit : on paie le temps restant en bobines, 15 bobines par heure entamée.
  Payer en bobines relance un cycle complet de 4 h (`energy.t` = maintenant).
- Bobines manquantes : conversion de gemmes par lot de 5 bobines entamé = 2 gemmes.
- Remboursement si l'ouverture échoue.
- Les boutons du Magasin (+100 bobines, +100 gemmes) et « RESET RESSOURCES » sont des outils de test :
  **réservés à l'admin, jamais accessibles aux joueurs**.

### Données par joueur
- collection : par film, `count`, rareté au moment du tirage, `rank`, note TMDB (`rating`),
  `isToWatch` / `isWatched` (exclusifs l'un de l'autre, modifiables par le joueur).
- Profil : `topFilms` (4 ids de films possédés, cases vides = null, un film par case), `favs` (2 genres, réalisateur et
  acteur favoris `{id, name, photo}`), `wishlist` (3 films `{id, title, year, poster}`, non possédés),
  `boostersOuverts` (statistique).

### Interface (ne pas modifier sans demande)
- 6 pages en carrousel : Magasin, Marché, Accueil, Vidéothèque, Cinéma, Amis. HUD profil + ressources (Billets sur la page Cinéma).
- Révélations Légendaire / Ultra très travaillées : **n'animer que `transform` et `opacity`**.

### Appels TMDB restants côté client
Depuis le 4d, le client n'appelle plus TMDB directement : détails d'un film (`getDetails`) et personnes
(`loadSuggestions`, `searchPeople`) passent par l'Edge Function `tmdb`. Les images restent servies par
`image.tmdb.org` (pas de clé). Aucune clé TMDB ne doit être dans `index.html`.

## Migration Supabase

Objectif : comptes Supabase, tirage et économie côté serveur, client en lecture seule sur les cartes.

1. **Schéma** (fait, appliqué) : `supabase/migrations/` (`profiles`, `films`, `collection`, `openings`, avec RLS).
2. Import du catalogue `films` : `node scripts/import-films.mjs [--test]` (Node, aucune dépendance npm).
   Lit `TMDB_API_KEY`, `SUPABASE_URL`, `SUPABASE_SECRET_KEY` dans `.env`. Cache de reprise dans `.import-cache/AAAA-MM/`.
   Fiches en upsert par lots, puis rangs/raretés remplacés d'un coup par `apply_film_ranks()` (service_role seulement),
   car `films.rank` est unique. Ne jamais supprimer de film : ceux sortis du classement passent à `rank = null`.
   Les tranches de rareté sont dupliquées dans le script : les garder identiques à `TIERS`.
3. `20261030140000_open_booster.sql` : `open_booster(p_use_gems)` (énergie/paiement + tirage + collection + `openings`,
   une seule transaction, échec = rien de débité) et `get_booster_state()` (lecture seule : soldes, énergie, prix).
   Refus = `{ok:false, reason:'need_gems'|'insufficient_funds', message, state}` ; rappeler avec `true` si le joueur
   accepte la conversion. Helpers internes `_energy_refresh`, `_booster_cost`, `_gems_for_reels`, `_pick_rarity`,
   `_state_json` (execute révoqué pour tous). Les cotes TIERS/DEMO_P sont dupliquées dans `_pick_rarity`.
   Tests manuels : `supabase/tests/open_booster.sql`. Reste à faire : fonctions admin (ressources, reset, mode démo)
   qui vérifient `profiles.is_admin`.
4. Client (`index.html`), découpé en morceaux testés en local (Live Server) avant chaque push :
   - **4a + 4b** (fusionnés : indissociables) : supabase-js 2.118.0 (CDN jsDelivr), session anonyme au démarrage
     (écran `#boot`), soldes/énergie/statistiques via `get_booster_state` → `applyState()`, collection chargée depuis
     `collection` + `films` dans `colCache` (pagination par 1 000), ouverture via `open_booster` (`payForBooster`),
     suivi à voir/vu écrit dans `collection`, outils admin (`.admin-only`, masqués si `is_admin` est faux).
     La clé TMDB devient facultative (bouton « Clé TMDB » de la Vidéothèque) : synopsis, personnes, liste de souhaits.
     Anciennes clés localStorage (`wallet`, `energy`, `collection`, `boostersOuverts`, `demo`, `rarity_model`) supprimées.
   - **4c** : Top Films, favoris, liste de souhaits lus/écrits dans `profiles` (`loadProfile`, `saveProfile` ; en cas de
     refus, on relit le serveur). Liste de souhaits : 30 films les plus populaires (`films` par `rank`) et recherche via
     `search_films()` (migration `20261030160000_film_search.sql` : `films.original_title`, extension `unaccent`).
     Le script d'import remplit `original_title` (cache `.import-cache/AAAA-MM-v2`). Plus aucun seuil TMDB côté client.
   - **4d** : Edge Function `supabase/functions/tmdb/index.ts` (déployée depuis le tableau de bord, secret
     `TMDB_API_KEY`, « Verify JWT » activé + `withSupabase({ auth: 'user' })`). Liste blanche : `/movie/{id}`,
     `/search/person`, `/person/popular`, `/trending/person/week`, paramètres validés. Le client appelle
     `sb.functions.invoke('tmdb', { body: { path, params } })` dans `tmdb()`. Plus d'écran ni de clé TMDB côté client.
     Toute modification de la fonction doit être recollée dans l'éditeur du tableau de bord puis redéployée.
   - **4e** : écran Paramètres (engrenage du Profil, `#acctModal`, section « COMPTE » du script). Sauvegarde = pseudo +
     e-mail, `updateUser({ email })` puis `verifyOtp({ type: 'email_change' })` : même `user.id`, le pseudo est écrit après
     vérification. « J'ai déjà un compte » = `signInWithOtp({ shouldCreateUser: false })` puis `verifyOtp({ type: 'email' })`,
     puis `reloadPlayer()` ; pas de fusion (avertissement si le compte anonyme a des cartes). Déconnexion
     `signOut({ scope: 'local' })`, réservée aux comptes rattachés. Constantes `OTP_LENGTH` (8, = réglage « Email OTP Length »),
     `OTP_TTL`, `OTP_RESEND` (60 s). **`EMAIL_READY = false`** tant que le SMTP et les modèles d'e-mail (« Change email
     address » et « Magic link » avec `{{ .Token }}`) ne sont pas configurés : sauvegarde, connexion et rappel masqués.
     Migration
     `20261104120000_username.sql` (appliquée) : pseudo 3–20 caractères (`USERNAME_RE` côté client, à garder identique),
     unique sans tenir compte des majuscules, `username_available()`, policy restrictive : pas de pseudo sur un compte anonyme.
   - **4f Google** : Supabase (8/11/2026, via Management API) : fournisseur Google activé (`GOOGLE_CLIENT_ID` /
     `GOOGLE_CLIENT_SECRET` de `.env`), *manual linking* activé, Site URL `https://boostercin.vercel.app`, Redirect URLs
     `https://boostercin.vercel.app/**` et `http://127.0.0.1:5500/**`. Client `flowType: 'pkce'`.
   - **4g Google obligatoire** (validé) : le jeu ne crée plus de compte anonyme (`ensureSession()` renvoie `hasSession`).
     Au démarrage, `startGate()` ouvre `#acctModal` en mode accueil (sans croix ni Échap ni Paramètres) tant que
     `needsGate()` : pas de session, compte anonyme ou pas de pseudo. Écran « Bienvenue » (`data-pane="google"`), un seul
     bouton « Continuer avec Google » + lien discret « Confidentialité » : `signInWithOAuth` (nouveau joueur ou retour sur un
     autre appareil), sauf ancien compte anonyme AVEC cartes (`keepsCards()`) → `linkIdentity` (même `user.id`). Si ce Google
     a déjà sa partie (`identity_already_exists`, lu dans `OAUTH_RET` avant l'init), bouton « Utiliser ce compte Google »
     (`signInWithOAuth`, cartes de l'appareil perdues). Mode noté dans `sessionStorage.oauthPending`. Puis « Ton pseudo »
     obligatoire s'il manque. Paramètres : e-mail masqué, Déconnexion (`signOut` local puis rechargement → « Bienvenue »),
     lien de confidentialité. Plus de rappel « Sauvegarde ta collection » ni d'`ACCOUNT_REQUIRED`. `account.anon` =
     `user.is_anonymous`. Parcours e-mail/OTP gardé mais masqué (`EMAIL_READY = false`). Le 8/11/2026 : « Allow anonymous
     sign-ins » désactivé (`external_anonymous_users_enabled = false`) et tous les comptes anonymes supprimés (13 sans
     carte, puis 6 avec cartes) : il ne reste que des comptes Google. Le cas `keepsCards()` / `linkIdentity` ne sert plus
     qu'aux sessions anonymes restées dans un navigateur : leur compte n'existe plus, le rafraîchissement du jeton échoue et
     la session est effacée (écran « Bienvenue ») ; tant que le jeton (1 h) n'a pas expiré, le démarrage peut échouer.
     4a à 4d ne doivent dépendre d'aucun e-mail.

5. **Mode Cinéma** (jeu de gestion idle), découpé en C0 → C5, chaque étape testée avant commit :
   - C0 (validé) : modèle de données et équilibrage ci-dessous.
   - *C1 à C6 décrivent l'ancien modèle par niveaux, remplacé par le § 6 (supprimé par `20261126120000_cinema_cleanup.sql`).*
   - **C1** (appliqué, testé) : `20261104140000_cinema.sql`. Équilibrage dans `cinema_levels` (coût, durée, revenu, bonus,
     salles requises par niveau de `screen`/`arcade`/`box_office`/`popcorn`/`vip`/`sound`), `cinema_params` (`cap_hours` 12,
     `empty_mult` 0,25, `gem_minutes` 10) et `cinema_rarity` (multiplicateurs) : lus par le client, modifiables sans migration.
     Joueur : `profiles.tickets` (Billets), `cinemas` (taux, caisse `banked`/`accrue_from`, `last_collect_at`, chantier),
     `cinema_screens` (film unique par salle, FK vers `collection`), `cinema_upgrades`. `_cinema_settle` fait le point à
     chaque appel (chantier échu, revenu au taux d'avant, nouveau taux). API : `get_cinema_state`, `collect_cash`,
     `start_build(kind)`, `finish_build_with_gems(p_max_gems)`, `set_screening(screen, film)` (film déplacé s'il est déjà
     projeté), `admin_add_tickets`, `admin_finish_build`, `admin_reset_cinema`. Tests : `supabase/tests/cinema.sql`.
   - **C2** (fait) : onglet « Cinéma » (6e page, avant Amis ; barre resserrée sous 360 px), HUD Billets + gemmes sans profil
     ni bobines, section « CINÉMA » du script : `applyCinema` (dates du serveur ramenées à l'horloge du téléphone via
     `server_now`), caisse qui monte localement jusqu'à `full_at`, jauge 12 h (`scaleX`), `collect_cash`, plan SVG simple
     `cinePlanSvg` (20 emplacements, hall, guichet, arcade, équipements, chantier + minuteur), outils admin. État relu à chaque
     visite de la page et au retour dans l'appli ; chantier échu → relecture du serveur.
   - **C3** (fait) : menu Salles / Arcade / Guichet / Équipements (`renderCineCards`, `nextBuild`) lu dans `cinema_levels` et
     `cinema_params` (`loadCineConfig`, une fois) ; refus affichés sur place, `start_build` revérifie. Bandeau du chantier
     (minuteur, prix du moment = règle de `_cinema_gem_price`) ; « Terminer » ouvre la fenêtre de paiement (`ctx: 'cine'`)
     puis `finish_build_with_gems(prix affiché)`.
   - **C4** (fait) : un appui sur une salle du plan (`[data-screen]`, aussi au clavier) ouvre la modale de sélection du Top
     Films en mode `pickTarget = 'cine'` : étiquette « ×multiplicateur · Salle n » (`cinema_rarity`, lu par `loadCineConfig`),
     bouton « Retirer » si la salle projette un film ; `chooseScreenFilm` → `set_screening` (film déplacé s'il était ailleurs).
   - **C5** (fait) : plan cartoon (`cinePlanSvg`, `cpScreen`, `cpEmpty`, `cpSite`, `cpHall`, `cpStreet`) : salles (moquette,
     fauteuils, écran, faisceau qui scintille si un film passe, affiche encadrée de sa rareté), béton pour les emplacements libres,
     chantier (hachures, plots, marteau), hall délabré → carrelage (guichet 1+) → plantes (3+) → dorures (5+), guichet à vitres,
     arcade néon, équipements dessinés, enseigne « CINÉMA » à ampoules (éteinte tant que le hall est délabré). Animations
     `.cp-*` en opacity/transform, en pause hors de la page Cinéma, coupées avec prefers-reduced-motion.
   - **C6 vue pixel art** (branche `cinema-vue`, à tester) : le plan SVG cartoon est remplacé par un canvas pixel art
     (`CINE_PLAN`, `CPX`, `cpRender`, `initCinePlan`) en vue de dessus trois quarts (sol vu de haut, murs du fond de face,
     murs de côté et de façade en épaisseur) : parquet à lattes, papier peint bordeaux + lambris, plinthes, ombres douces,
     néons « CINÉMA » / « BILLETS », affiches imaginaires, cordons, pop-corn. Dessiné une fois à 16 px par case puis agrandi
     par un facteur entier (`image-rendering: pixelated`). **Règle de rendu** : une pièce occupe exactement ses cases ; tout
     ce qui lui appartient (dessus des murs, mur du fond, sol, épaisseurs, façade, plinthes, ombres, décor, paillasson) est
     dessiné dans son rectangle de cases (`cpZones`, `drawRoom` avec `clip`) ; de haut en bas : CAP · mur du fond WH · sol ·
     CAP · face avant FRONT, CAP à gauche et à droite ; les portes laissent passer le sol. Décor par type dans `DECOR`.
     Affichage : zoom 1 à 5 traduit en pixels PHYSIQUES entiers (`cpv.ds = round(niveau × devicePixelRatio)`), décalage
     arrondi au pixel physique (`cpPlace`). Hors pièces : aplat violet + quadrillage seulement (vérifié pixel par pixel). Le plan glisse au doigt / à la souris (pointeurs, `transform`),
     zoom ×1 à ×5 au pincement ou à la molette ; le carrousel ignore les gestes commencés sur `.cine-plan`. Base identique
     pour tous : couloir d'accueil (entrée + paillasson) et guichet (comptoir, caisse, file entre cordons) ; le reste de la
     grille est verrouillé (violet sombre, grille légère). Le plan n'a pas encore de salles : le choix du film se fait par
     les puces « Salle n » de l'onglet Salles (`screenChips`). Serveur et économie inchangés. Référence visuelle dans
     `ref/` (ignoré par git, ne pas publier).
6. **Cinéma jouable sur le plan** (branche `cinema-jeu`, étapes J1 → J6, « commit » de l'utilisateur à chaque étape).
   Décidé : plan en plein écran (jusqu'à la barre du bas) avec HUD par-dessus (Billets/Gemmes en haut, « Récolter la caisse »
   en bas avec anneau 12 h et revenu/h, colonne de boutons ronds à droite : Construire, Mes pièces, outils admin) ; on touche
   une case violette collée au bâtiment → type, taille (prix, durée) → aperçu fantôme vert/rouge, décalable le long du mur
   et pivotable ; chantier dessiné (échafaudage, rubalise, temps restant, finir en gemmes) ; salle de projection = choix
   du film (modale existante) ; arcade = 1 machine offerte puis machines achetées et déplaçables ; toilettes et
   boutique/snacks = bonus pour tout le cinéma ; couloir = relier ; décor animé sans récompense (transform/opacity).
   Découpage : J1 serveur · J2 plein écran + HUD · J3 construction (menu, fantôme, rotation) · J4 chantier dessiné ·
   J5 rôles des pièces · J6 animations du décor.
   - **J1** (appliqué, testé) : `20261125120000_cinema_rooms.sql`, **à côté** de l'ancien modèle (le site en ligne utilise
     encore `get_cinema_state`, `start_build`…) : tables et fonctions `cine_*`, seuls `profiles.tickets/gems` sont partagés.
     À la fusion dans main : migration de nettoyage (supprimer `cinemas`, `cinema_screens`, `cinema_upgrades`,
     `cinema_levels`, `cinema_params` et les anciennes fonctions ; garder `cinema_rarity`), **avec confirmation**.
     - Équilibrage : `cine_params` (grille 40 × 40, `cap_hours` 12, `empty_mult` 0,25, `gem_minutes` 10, `price_growth` 1,5,
       `first_screen_free` 1, `machine_cost` 100, `machine_growth` 1,5, `machine_income` 10), `cine_room_types`
       (type × taille S/M/L : w, h, prix par case, minutes, revenu, bonus %), `cine_box_office` (niveaux du guichet, +10 %
       par niveau), `cinema_rarity` (partagée).
     - Tailles (w × h, avant rotation) : projection 4×5 / 5×6 / 6×8 (20 billets/case ; 20 / 35 / 60 par h × rareté) ;
       arcade 4×5 / 5×6 / 6×7 (20/case ; 10 par h et par machine) ; toilettes 4×4 / 4×5 / 5×5 (10/case ; +5 / +10 / +15 %) ;
       boutique 4×4 / 4×5 / 5×5 (15/case ; +8 / +15 / +25 %) ; couloir 4×4 / 4×6 / 4×8 (5/case). Durées 15 / 45 / 120 min
       (couloir 5 / 10 / 20). Minimum 4 × 4 cases : en vue ¾ le haut d'une pièce (CAP + mur du fond) prend plus de 2 cases.
       Prix = cases × prix/case × 1,5^(pièces de ce type déjà possédées) ; 1re salle de projection offerte et immédiate.
     - Joueur : `cine_states` (caisse, taux, niveau du guichet, chantier unique : `build_room_id` ou `build_box_office`),
       `cine_rooms` (`id, type, size, x, y, w, h, doors, film_id, built_at` ; `built_at` null = en chantier ; base créée au
       1er appel : `hall` (13, 30, 6 × 10, entrée au sud sur le bord de la grille) et `box_office` (19, 32, 8 × 7)),
       `cine_machines` (case relative à la salle).
     - **Règles de pose** (à reproduire à l'identique dans l'aperçu fantôme) : dans la grille, aucune case commune avec une
       autre pièce (chantier compris), et un mur commun avec une pièce construite assez long pour une porte. Porte sur un mur
       vertical (e/w) : rangées [y + 2, y + h − 1) des deux pièces, 1 à 3 cases, centrée ; sur un mur horizontal (n/s) :
       colonnes [x + 1, x + w − 1) des deux pièces, 2 cases (il faut ≥ 2), centrée. Si plusieurs voisins : mur le plus long,
       puis couloir/hall, puis la pièce la plus ancienne. La porte est ajoutée aux `doors` des deux pièces :
       `{side, at, len, to: id de l'autre pièce}` (`to` null = entrée du cinéma). Sol d'une arcade pour les machines :
       colonnes [1, w − 1), rangées [2, h − 1) ; 1re machine offerte en (1, 2).
     - Revenu = [Σ projection (revenu × rareté, 0,25 sans film) + machines × 10] × (1 + bonus % guichet + toilettes + boutiques).
     - API (refus `{ok:false, reason, message, state}`) : `cine_get_state`, `cine_collect`,
       `cine_build_room(type, size, x, y, rotated)` (busy, out_of_grid, overlap, no_door, insufficient_tickets),
       `cine_upgrade_box_office`, `cine_finish_with_gems(max)`, `cine_set_film(room, film)`,
       `cine_buy_machine(room, x, y)` / `cine_move_machine(machine, x, y)` (bad_cell, cell_taken) ; admin :
       `cine_admin_add_tickets`, `cine_admin_finish_build`, `cine_admin_reset` (retour à la base, Billets gardés).
       L'état renvoie aussi `offers` (prix et durée du moment de chaque pièce), `machine_price`, `box_office.next` : le
       client ne calcule aucun prix.
     - Tests : `node supabase/tests/cinema_rooms.mjs .env <migration|->` (44 vérifications dans une transaction annulée).
   - **J2** (à tester) : page Cinéma = plan plein écran (`.cine-plan` du haut jusqu'à la barre), plus de titre ni de menus ;
     HUD par-dessus (`.cine-ui`, ignoré par le carrousel) : Billets + gemmes du HUD général en haut, colonne `.cine-side`
     (🔨 Construire : simple bulle d'annonce jusqu'à J3 ; 📋 Mes pièces avec pastille si chantier ; 🎟️ ⏩ ↺ admin),
     caisse flottante `.cine-collect` (anneau SVG `stroke-dashoffset` mis à jour chaque seconde, montant, revenu/h, « pleine
     dans… »). Panneau `#cineSheet` « Mes pièces » : chaque pièce (état, film et multiplicateur, revenu/h, bonus), « Choisir /
     Changer le film » (modale du Top Films, `pickTarget 'cine'`, slotIndex = id de la pièce → `cine_set_film`), « Finir »
     en gemmes (fenêtre de paiement → `cine_finish_with_gems`), amélioration du guichet (`cine_upgrade_box_office`).
     Client entièrement branché sur `cine_*` (`cineCall` : appel, état appliqué, refus affiché) ; config lue une fois dans
     `cine_params` + `cinema_rarity`. Plan : pièces de `state.rooms` (`cinePlanSet`, redessiné seulement si les pièces
     changent ; base `CINE_BASE` affichée avant la 1re lecture), grille 40 × 40, porte au nord = mur du fond ouvert
     (le décor du mur — néons, affiches, tableau, applique — saute les ouvertures : `onDoor`), chantier provisoire
     (béton + rubalise, J4 le dessinera vraiment), pièces neuves encore sans mobilier (J5).
     Banc d'essai : état réel enregistré dans une transaction annulée + page sans serveur (rpc remplacé), captures via iframe
     (Chrome sans tête ne descend pas sous ~500 px ; transitions CSS figées : `--force-prefers-reduced-motion`).
     Piège : les classes globales `.stack`, `.film` existent déjà (préfixer les nouvelles classes).
   - **J3** (à tester) : construction sur le plan. Scène `#cpStage` = 3 calques qui glissent ensemble (`cpCanvas` plan,
     `cpHl` surbrillance des emplacements, pulsation en opacity ; `cpGhost` aperçu). Emplacement = case libre collée à une
     pièce construite (`cineSpots`). Un appui court sans glisser (< 8 px, un seul doigt) sur un emplacement (`cineTap`)
     ouvre `#cineBuildSheet` : type (prix « dès … » = `offers`) puis taille (cases, gain, durée, prix, « il manque … »).
     Aperçu `ghost` = {type, size, rot, side, wall, along} : collé au mur côté `side`, décalé de `along` ; place initiale =
     la plus proche du doigt qui soit valide (`ghostSeat`). Barre `#cineGhostBar` : ✕, ◀ ▶ (▲ ▼ sur un mur vertical),
     ⟳ pivoter, « Construire » (prix ; gris si place invalide ou billets insuffisants). Toucher un autre emplacement
     déplace l'aperçu. Vert/rouge et porte dorée calculés par `cineDoor` / `cineCheck`, copies exactes de `_cine_door` et
     des contrôles de `cine_build_room` (mêmes messages) ; le serveur revérifie. 🔨 bascule la surbrillance ; Échap ferme.
     Test : `node supabase/tests/cinema_rules.mjs .env index.html 800` compare client et serveur (800 placements, 0 écart).
   - **J4** (à tester) : chantier dessiné dans le canvas (`drawSite`, dans le rectangle de la pièce, clip) : dalle de béton
     à joints, mur du fond en briques à moitié monté, échafaudage (`scaffold` : poteaux, planchers, croisillons), premiers
     rangs de briques sur les murs, rubalise sur poteaux, matériel selon la place (sable, briques, plot, brouette, sac ;
     graine = id de la pièce). Amélioration du guichet : échafaudage + rubalise par-dessus le guichet (`siteOver`).
     `cpBuild` ({kind, room_id}) fait partie de la signature du plan. Étiquette HTML `.cp-tag` dans `#cpTags` (dans la
     scène : suit glissement et zoom, texte net) au centre de la pièce : nom, temps restant (chaque seconde,
     `tickPlanTags`), « Finir N 💎 » → fenêtre de paiement (prix = `gemPriceNow`, le serveur refuse s'il a monté) ; le
     pointerdown sur `.cp-fin` n'est pas capturé par le plan. Chantier terminé (état précédent comparé dans
     `applyCinema`) : « ✨ Terminé ! » / « Guichet niv. n ! » qui s'envole (`planBurst`, transform + opacity).
   - **J5** (à tester) : mobilier par type dans `DECOR` (le décor reçoit `(z, r)`, r = pièce avec `film` et `machines`,
     qui font partie de la signature du plan) : projection = moquette, écran entre rideaux placé dans la plus grande partie
     du mur du fond sans porte (image claire propre au film, faisceau ; écran gris sans film), rangées de fauteuils (allée
     centrale si large) ; arcade = moquette néon, enseigne « ARCADE », bornes `machine()` aux cases de l'état (12 × 24 px,
     pied en bas de la case, dessinées de haut en bas) ; toilettes = carrelage, plaque « WC », miroirs + lavabos, cabines ;
     boutique = carrelage crème, « SNACKS », comptoir (pot de pop-corn, bocaux), machine à pop-corn, frigo ; couloir = tapis
     dans la longueur, affiche, applique, plantes. Police : D, K, W ajoutés. Titre du film (ou « choisir un film ») en haut
     de chaque salle (`.cp-film`, masqué au zoom 1). Toucher une pièce (`roomTap`) : salle → modale du film ; arcade →
     mode Arcade (`arc`, barre `#cineArcBar` : nombre / maximum de machines, revenu, « Acheter » prix → mode achat, cases
     libres du sol marquées → `cine_buy_machine` ; toucher une borne → la choisir (cadre doré) → case libre →
     `cine_move_machine`) ; toilettes, boutique, couloir, guichet, hall → bulle avec leur rôle / bonus. « Gérer » sur
     l'arcade dans Mes pièces. Les décors purement visuels (pop-corn qui éclate, caisse qui sonne…) viennent en J6.
   - **J6** (à tester) : décor vivant, purement visuel (aucune récompense, aucun appel au serveur). Pendant le dessin, les
     éléments s'inscrivent dans `cpSpots` ({kind, x, y, w, h, room, color}, pixels de dessin ; `spot()` dans les fonctions
     de décor, `curRoom` = pièce en cours). Calque `#cpFx` dans la scène : ambiance reconstruite à chaque dessin
     (`cpBuildFx`) — halo des néons qui grésille (`fx-flicker`), appliques qui respirent, faisceau du projecteur qui
     papillote — en CSS opacity seulement, en pause hors de la page Cinéma, coupée avec prefers-reduced-motion. Toucher un
     élément d'une pièce construite (hors construction et mode Arcade ; `spotAt` = le plus petit sous le doigt) → `playFx` :
     pop-corn qui éclate (`fxBits`), caisse du guichet « Ka-ching ! » (`fxSay` + pièces + comptoir qui vibre ; pas de son,
     le jeu n'a pas d'audio), bonbons de la boutique, néon qui s'éteint et se rallume (cache sombre), affiche / tableau qui
     se balancent et plante qui ondule (`liftSprite` : copie du morceau de plan animée par-dessus), applique qui grésille,
     frigo qui sursaute ; borne choisie dans le mode Arcade qui sursaute (`fxMachine`). Web Animations transform + opacity,
     éléments retirés à la fin. Toucher ailleurs dans la pièce garde son rôle (film, arcade, bulle).
   - **Nettoyage** (appliqué le 27/11/2026, après la fusion) : `20261126120000_cinema_cleanup.sql`. Caisse de l'ancien
     cinéma versée en Billets, 19 fonctions et 5 tables de l'ancien modèle supprimées ; `cinema_rarity` gardée.

7. **Corrections et améliorations du Cinéma** (branche `cinema-jeu` recréée depuis main, étapes K1 → K5, « commit » à
   chaque étape) : K1 serveur · K2 dessin (profondeur, portes discrètes, couloirs à murs bas et 4 sols, moquette d'arcade
   régulière) · K3 salles × 2 + affiche du film sur l'écran (entière, centrée, bandes sombres, pixelisée, halo) · K4 tracé
   des couloirs au doigt · K5 passages devant les portes (machines et mobilier).
   - **K1** (appliqué le 27/11/2026, testé) : `20261127120000_cinema_corridors.sql`.
     - Remise à la base de tous les cinémas, avec remboursement des Billets dépensés (pièces, machines achetées, niveaux du
       guichet, caisse ; calcul avec l'équilibrage d'avant) ; gemmes non remboursées.
     - Tailles : salles 8×10 / 10×12 / 12×16 à 5 billets/case (mêmes prix qu'avant : 400 / 600 / 960 × 1,5^n) ; arcades
       7×7 / 8×8 / 9×9 à 9 billets/case, `max_machines` 6 / 12 / 20 (colonne de `cine_room_types`). Les lignes 'corridor'
       sont restées dans les offres pour l'ancien client jusqu'à la fusion. Retirées le 30/11/2026
       par `20261130130000_cinema_drop_rect_corridors.sql` (appliquée), qui supprime ces 3 lignes
       et limite `cine_room_types.type` à projection / arcade / toilets / snacks (tests 1d, 1e de `cinema_corridors.mjs`).
     - `cine_cells` (user_id, x, y, room_id ; clé primaire = une case ne peut être occupée qu'une fois) : toutes les pièces,
       base comprise (`_cine_fill`). Chevauchement et voisinage calculés case par case.
     - Couloirs libres : `cine_build_corridor(cells [[x,y],…], floor)` ; 1 à `corridor_max_cells` (40) cases d'un seul tenant,
       pas de carré 4 × 4 plein (`corridor_max_width` 3), sol parquet / carpet / tiles / marble (`cine_rooms.floor`),
       prix = cases × `corridor_cost` (5), durée = max(`corridor_min_seconds` 60, cases × `corridor_seconds` 20) ; doit toucher
       un couloir construit (raccord sans porte) ou ouvrir une porte dans au moins une pièce construite (une porte par pièce
       touchée, `_cine_corridor_door`). Refus : busy, bad_shape, too_long, too_wide, out_of_grid, overlap, no_door,
       insufficient_tickets. Couloir : x, y, w, h = rectangle englobant ; `cells` dans l'état.
     - Portes (`_cine_rect_door`, `_cine_corridor_door`, `_cine_wall_ok`) : bandes inchangées (mur e/w : rangées
       [y + 2, y + h − 1) ; mur n/s : colonnes [x + 1, x + w − 1)), couloir sans bande, **aucune porte sur le mur nord
       d'une salle de projection** ; plus longue suite de positions valides (murs dans l'ordre n, s, e, w, la première
       l'emporte), porte = min(3, suite) cases centrée (aussi sur les murs n/s, 1 case possible). Porte d'une pièce :
       `{side, at, len, to}` ; porte notée sur un couloir : `{side, x, y, len, to}` (x, y = 1re case du couloir).
     - Passages (`_cine_passage`) : la case juste devant chaque porte (n : rangée 2, s : h − 2, w : colonne 1, e : w − 2).
       Arcade : emplacements = sol hors passages (`_cine_slot`), maximum = min(max de la taille, emplacements)
       (`_cine_machine_max`, `max_machines` de chaque arcade dans l'état) ; 1re machine sur le 1er emplacement ; achat
       (refus full / bad_cell) et déplacement seulement sur un emplacement ; une nouvelle porte déplace les machines gênées
       vers l'emplacement libre le plus proche (`_cine_fit_machines`, exception si impossible). Profondeur d'1 case : avec 2,
       une petite arcade pouvait n'avoir plus aucun emplacement avec une porte sur chaque mur (calcul du pire cas).
     - Tests : `node supabase/tests/cinema_corridors.mjs .env <migration|->` (38 vérifications, transaction annulée),
       remplace `cinema_rooms.mjs`. `cinema_rules.mjs` (règles du client) sera mis à jour en K2/K4 avec le client.
   - **K2** (à tester) : dessin.
     - Occupation côté client : `cpOcc` ("x,y" → pièce, cases des couloirs comprises ; `cpBuildOcc` à chaque état),
       `cellOwner` ; `roomAt` = `cellOwner`. L'état garde `cells` et `floor` des couloirs.
     - Profondeur, dans chaque pièce (découpée à ses cases) : sol · mur du fond · portes du mur du fond · ombres · mobilier
       · dessus des murs et façade. La porte au nord n'est plus un trou (le parquet ne traverse plus le mur, rien ne recoupe le
       mobilier) : `doorway` = ouverture sombre + encadrement doré dans le mur du fond, dessus du mur continu ; porte au sud :
       montants dorés dans la façade. Graine du parquet = position de la pièce (et non son rang dans la liste).
     - Couloirs (`drawCorridor`) : découpés à leurs propres cases ; sol `floorFill` parquet / carpet (moquette rouge à
       losange doré par case) / tiles (damier crème-bordeaux 8 px) / marble (dalles + veines) ; murs bas = simple bordure
       (dessus 3 px + ombre) sur chaque côté qui ne donne ni sur un autre couloir (le sol continue) ni sur une porte d'une
       pièce (`doorCells`, seuil doré) ; couloir en chantier = béton + rubalise sur les bords + plot. Plus de mobilier dans
       les couloirs. Étiquette du chantier sur la case du milieu (`tagPos`).
     - Arcade : moquette à motif régulier de 16 × 16 px calé sur la grille (losange, croix cyan, points jaunes et roses).
     - Règles de pose du client recopiées des nouvelles du serveur (`wallOk`, `cineDoor(n, o)` avec n.type, `cineCheck`
       sur `cpOcc`, `cineSpots` autour de toutes les cases construites) ; « Couloir » retiré du menu Construire (tracé en K4).
     - Vérifié : `cinema_rules.mjs` (800 placements autour de couloirs de 1, 2, 3 cases et d'une salle : 0 écart) ; captures
       de 4 scénarios construits sur le serveur (arcade avec un couloir par côté, salle avec couloirs à l'ouest, à l'est, au
       sud et le long de l'écran, couloirs de 1 / 2 / 3 cases en angle, 4 sols) aux zooms ×2 à ×4, densités 1 à 3 ; aucun
       pixel dans les cases vides (fond + grille seulement) ; chaque pièce redessinée seule = mêmes pixels dans ses cases.
   - **K3** (à tester) : salles de projection × 2 (tailles déjà côté serveur depuis K1). Décor `projection` : estrade en bois
     au pied de l'écran ; écran dans la plus grande partie libre du mur du fond (rideaux plissés de 9 px, lambrequin doré,
     cadre) ; faisceau adouci.
     - **Échelle commune** (commentaire en tête du décor dans `cpRender`) : 1 case = 16 px = la place d'une personne
       debout (personnage ≈ 10 × 24 px) ; un meuble posé sur une case fait au plus 14 px de large (borne 12 × 24, frigo
       12 × 22, fauteuil 12 × 13, pop-corn 16 × 30, plante 8 × 18 ; comptoir ≈ 18 px de haut). Fauteuils : un par case,
       colonnes 2 à w − 3 (allées le long des murs), rangées 3 à h − 3 (estrade devant, allée au fond), allée centrale
       d'une case (balisée) dès 10 cases de large. Le nombre de fauteuils n'entre pas dans les revenus (taille × rareté).
     - **Calques** : le plan (`cpCanvas`) ne reçoit que sols, murs et décor fixe ; les objets animables (`obj(kind, x, y,
       w, h, draw)` : affiches, tableau, plantes, machine à pop-corn, frigo, comptoirs du guichet et de la boutique avec
       ce qui est posé dessus, bornes d'arcade) sont dessinés sur `#cpObj` (au-dessus, même taille), dans l'ordre du
       dessin, chacun découpé à sa pièce (`cpPaint` : redessine un objet avec `painting` = vrai, sur n'importe quel
       contexte). Animation (`liftSprite`) : l'objet seul sur fond transparent, retiré de son calque pendant l'animation
       (`objRedraw` efface son rectangle et redessine les voisins), remis à la fin (`sprite.done()`). Le sol et les murs
       ne bougent jamais. Tout nouvel objet animable doit passer par `obj()`.
     - Affiche : `spot('screen', …, {poster})` → `<canvas class="fx-poster">` dans `#cpFx`, à 4 × la résolution du plan
       (très légèrement pixelisée), affiche TMDB `w185` chargée en `crossOrigin = 'anonymous'` (TMDB répond
       `Access-Control-Allow-Origin: *`), entière, centrée ; le reste de l'écran = dégradé horizontal de 3 couleurs
       dominantes (`posterColors` : affiche réduite à 24 × 36, couleurs regroupées par 16 niveaux, vives favorisées, assez
       différentes ; assombries), halo radial par-dessus + `box-shadow`. Dégradé neutre tant que l'affiche n'est pas là ou
       si ses pixels sont illisibles (rechargée alors sans crossOrigin). Cache `posterCache` par affiche. L'écran n'est pas
       un élément de décor touchable (toucher la salle ouvre toujours le choix du film).
     - Vérifié : captures des 3 tailles de salle à côté d'une arcade (zooms ×2 / ×3, densités 2 / 3), animation figée à
       mi-course (affiche, pop-corn, comptoir) ; contrôles : cases vides intactes (plan + objets), chaque pièce redessinée
       seule = mêmes pixels (plan + objets), objet animé : sol inchangé, sprite à fond transparent, objet remis à
       l'identique.
   - **K4** (à tester) : couloirs tracés au doigt. « Couloir » revient dans le menu Construire (prix « 5 🎟/case ») →
     `startTrace(case touchée)` ; 🔨, ✕ ou Échap annulent. `trace` = {w, floor, path:[{x, y, ox, oy}]} ; largeur et sol
     gardés pour le tracé suivant (`traceW`, `traceFloor`, mémoire de la session seulement).
     - Gestes : un doigt posé sur une case en surbrillance (tracé vide) ou sur le bout du tracé (ou une case voisine) trace
       (`traceStart` / `traceMove` dans les gestes du plan, `traceId`) ; ailleurs, il déplace le plan ; deux doigts zooment
       (le tracé s'arrête). `traceTo` avance case par case (horizontal d'abord), revenir sur l'avant-dernière case efface la
       dernière, une case déjà dans le tracé ou occupée arrête ; au-delà de `max_cells`, la case est refusée (message).
     - Largeur : chaque case du tracé porte un carré w × w (décalage ox, oy ∈ [−(w − 1), 0]) ; `traceOffset` garde le
       décalage précédent s'il est libre, sinon le plus centré libre (le couloir ne mord pas sur le bâtiment) ;
       `traceRefit` quand la largeur change. Cases envoyées = union des carrés (`traceCells`).
     - Aperçu : `corridorCheck(cells)` = copie de `cine_build_corridor` (mêmes contrôles, même ordre, mêmes messages ;
       billets montrés à part) et `corridorDoor` = copie de `_cine_corridor_door` ; cases vertes / rouges, portes dorées
       dans les pièces touchées, bout du tracé en blanc. Barre `#cineTraceBar` : nom, sol, nombre de cases, durée, message,
       largeur 1 / 2 / 3, 4 sols (pastilles), ✕, ↶ (dernière case), « Construire » + prix → `cine_build_corridor`.
     - Vérifié : `cinema_rules.mjs` compare aussi 400 couloirs aléatoires (marches de 1 à 3 cases de large, angles,
       départs collés au bâtiment ou isolés) : 0 écart, portes identiques sur 143 couloirs valides ; gestes simulés
       (menu → tracé en L avec 3 portes, retour en arrière, déplacement du plan hors du tracé, largeur 2, marbre, ↶,
       envoi des bonnes cases) ; captures d'un tracé de 3 cases valide et d'un tracé isolé refusé.
     - **Bug corrigé** (`20261130120000_cinema_corridor_fix.sql`, appliqué le 30/11/2026) : la construction d'un couloir
       échouait toujours depuis le jeu (HTTP 400 « DELETE requires a WHERE clause »). Supabase charge **pg_safeupdate**
       pour les requêtes de l'API (PostgREST) : tout DELETE / UPDATE sans WHERE est refusé. `cine_build_corridor` vidait
       sa table temporaire par `delete from pg_temp.cine_trace;` → `where true`. Les tests SQL ne le voyaient pas : en
       connexion directe, l'extension n'est pas chargée (et ne peut pas l'être : « access to library "safeupdate" is not
       allowed »). **Règle : toujours une clause WHERE sur DELETE / UPDATE dans les fonctions** ; le test 00 de
       `cinema_corridors.mjs` vérifie le texte de toutes les fonctions du Cinéma.
     - Test de bout en bout `node supabase/tests/cinema_e2e.mjs .env` : joueur de test créé par l'API admin, connecté,
       toutes les actions du Cinéma par l'API comme le jeu (couloir droit parquet, en angle moquette, 2 de large carrelage,
       en angle 3 de large marbre, salle + film, arcade, gemmes, machine achetée et déplacée, guichet, caisse, refus en
       français) ; joueur toujours supprimé à la fin. À lancer après toute migration du Cinéma.
     - Message de refus : `#cineErr` sorti du bloc de la caisse (qui est masqué pendant le tracé, l'aperçu et le mode
       Arcade) → visible dans tous les modes, au-dessus des barres ; `frErr` : une erreur technique en anglais devient
       « L'action n'a pas pu se faire (erreur du serveur)… » (détail dans la console), les refus du serveur restent tels quels.
   - **K5** (à tester) : passages devant les portes, côté client (le serveur les applique aux machines depuis K1).
     - Dessin (`cpRender`) : `passCells(r)` = cases absolues devant les portes de la pièce (même règle que
       `_cine_passage`), `curPass` pour la pièce en cours. Mobilier posé au sol dont le pied tombe sur un passage
       (`footFree`) : pas dessiné — plantes, machine à pop-corn, frigo, poteaux à cordon du hall et de la file du guichet
       (cordon seulement entre deux poteaux gardés), cabines des toilettes, fauteuils. Comptoirs (guichet, boutique) coupés
       autour des passages (`passSpans` : une case compte si le comptoir y mord d'au moins 7 px ; `deskParts` : morceaux
       d'au moins 24 px) ; objets posés dessus glissés sur le morceau libre le plus proche (`placeOn` / `putOn`) ; porte au
       nord de la boutique : le comptoir descend d'une case. Conséquence visible sur la base : le comptoir du guichet commence
       après le passage de la porte du hall, le 1er poteau de la file est retiré ; dans le hall, les poteaux devant la
       porte du guichet sont retirés.
     - Mode Arcade : `arcPassage` / `arcSlot` = copies exactes de `_cine_passage` / `_cine_slot` ; passages montrés en
       bande dorée hachurée ; cases libres (achat, déplacement) = emplacements seulement ; maximum = `max_machines` du
       serveur ; toucher un passage : « Cette case reste libre : c'est le passage devant une porte. »
     - Vérifié : `cinema_rules.mjs` compare aussi les emplacements de machines case par case (arcade avec portes à l'ouest
       et au nord : 49 / 49 identiques) ; scénario « portes devant le mobilier » (boutique ouverte par le haut, toilettes
       par le bas, guichet à 4 portes, arcade) ; contrôles de débordement et d'animation sur 5 scénarios, 0 écart.

### Décisions
- Collections localStorage existantes : on repart de zéro, pas d'import.
- Correspondance localStorage → Supabase : `wallet` → `profiles.reels/gems`, `energy` → `profiles.energy_n/energy_t`,
  `boostersOuverts` → `profiles.boosters_opened`, `demo` → `profiles.demo_mode` (admin seulement),
  `collection[id].rating` → `films.vote_average`, `isToWatch/isWatched` → `collection.is_to_watch/is_watched`.
- Admin : `profiles.is_admin`, posé à la main dans le SQL Editor, jamais modifiable par le client.

### À décider plus tard
- Le catalogue contient des courts-métrages (ex. « Chassé-croisé », Looney Tunes de 1951). Envisager un filtre de durée
  (`with_runtime.gte` sur `/discover`) lors d'une prochaine mise à jour du catalogue : à appliquer aussi dans le jeu
  tant que le client calcule ses propres classements.

## Règles

- **Langue** : toujours répondre en français.
- **Secrets** : les clés sont dans `.env` (ignoré par git). Ne jamais afficher ni lire son contenu dans la conversation.
  Seule la *publishable key* Supabase peut apparaître dans `index.html` ; jamais la secret/service_role key ni la clé TMDB.
  **Ne jamais afficher un secret, ni demander à l'utilisateur d'en coller un dans le chat** : s'il en manque un, lui demander
  de l'ajouter lui-même dans `.env` (seuls les *noms* des variables peuvent être listés, `grep -o '^[A-Z_]*=' .env`).
- **Confirmation obligatoire avant toute action irréversible** : suppression de données (joueurs réels, cartes, tables,
  colonnes), reset de la base ou du cinéma d'un vrai joueur, changement des réglages Auth ou de la sécurité (RLS, grants,
  policies, clés, URL autorisées, SMTP). Seule exception : les joueurs de test créés par Claude, supprimés sans demander.
- **Accès Supabase en autonomie** (migrations, tests, Edge Functions, secrets des fonctions) via `.env` :
  `SUPABASE_DB_URL` (base) et `SUPABASE_ACCESS_TOKEN` (CLI / Management API, projet `tubjlfbqadwgclhbfuco`, ex.
  `npx supabase functions deploy tmdb --project-ref tubjlfbqadwgclhbfuco`, `npx supabase secrets set … --project-ref …`
  avec les valeurs lues depuis `.env`, jamais écrites en clair dans la commande affichée).
- **Le client n'écrit jamais de cartes** : pas de `insert`/`delete` sur `collection` ni `openings`, aucun droit d'écriture sur
  `films`. Toute écriture de cartes, de bobines/gemmes, d'énergie ou de `is_admin`/`demo_mode` passe par des fonctions
  `security definer`. Le client ne peut modifier que `profiles.username/top_films/favs/wishlist` et
  `collection.is_to_watch/is_watched` (grants par colonne).
- **Le projet Supabase n'expose pas automatiquement les nouvelles tables et active la RLS d'office.** Chaque migration doit :
  - `enable row level security` sur chaque table ;
  - faire des `grant` explicites et minimaux (tables, colonnes, types **et** fonctions) à `anon`, `authenticated`, `service_role` ;
  - écrire les policies RLS correspondantes ;
  - pour chaque fonction : `revoke execute ... from public, anon, authenticated` puis `grant` seulement à qui doit l'appeler,
    et `set search_path = ''` (noms qualifiés `public.`, `auth.`) sur les fonctions `security definer`.
- Les utilisateurs anonymes ont aussi le rôle `authenticated` (claim JWT `is_anonymous`).
- Dans les policies, écrire `(select auth.uid())` plutôt que `auth.uid()` (évalué une seule fois).
- Migrations : `supabase/migrations/AAAAMMJJHHMMSS_nom.sql`. Ne jamais modifier une migration déjà appliquée : en ajouter une nouvelle.
- **Claude applique lui-même les migrations et les tests** (plus de copier-coller dans le SQL Editor) :
  - connexion : `SUPABASE_DB_URL` dans `.env` (session pooler), chargée sans jamais afficher sa valeur
    (`set -a; . ./.env; set +a`) et masquée dans les sorties ;
  - avant d'appliquer : vérifier l'état réel (`npx supabase migration list --db-url "$SUPABASE_DB_URL"`, tables et fonctions
    existantes), puis `npx supabase db push --dry-run --db-url …`, puis `db push --yes`. L'historique
    `supabase_migrations.schema_migrations` est à jour depuis le 4/11/2026 (migrations 1 à 8 marquées appliquées par
    `migration repair`) : ne plus appliquer de SQL hors `db push` ;
  - tests : créer un joueur de test via l'API admin (`SUPABASE_URL` + `SUPABASE_SECRET_KEY`, e-mail confirmé), exécuter
    chaque bloc de `supabase/tests/*.sql` en tant que ce joueur (`set local role authenticated` + `request.jwt.claims`),
    vérifier chaque résultat attendu, puis **toujours** supprimer le joueur de test (même en cas d'échec) ;
  - rendre compte : migrations appliquées, tests réussis / ratés.
- Code : suivre le style d'`index.html` (commentaires en français, JS vanilla, pas de dépendance de build).
