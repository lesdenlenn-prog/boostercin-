-- =====================================================================
-- CINÉMA : retrait des anciennes offres de couloirs rectangulaires (tailles S / M / L de cine_room_types).
-- Gardées depuis K1 pour l'ancien client ; depuis la mise en ligne de K4 (30/11/2026), les couloirs se tracent
-- case par case (cine_build_corridor) et plus rien n'utilise ces offres. Aucun couloir rectangulaire n'a été construit.
-- Effets : cine_build_room('corridor', …) répond « Pièce inconnue » ; l'état ne contient plus d'offre 'corridor' ;
-- une contrainte empêche de les réintroduire. Les couloirs tracés (cine_rooms.type = 'corridor') ne sont pas touchés.
-- =====================================================================

delete from public.cine_room_types where type = 'corridor';

alter table public.cine_room_types drop constraint cine_room_types_type_check;
alter table public.cine_room_types add constraint cine_room_types_type_check
  check (type in ('projection', 'arcade', 'toilets', 'snacks'));
