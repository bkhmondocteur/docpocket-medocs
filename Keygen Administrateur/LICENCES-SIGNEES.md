# Licences médecin signées

Le médecin saisit le nom, le prénom, le numéro d’ordre et la licence. La fonction Supabase `activate-doctor` vérifie ces informations et crée ou retrouve le compte technique du cabinet. DocPocket n’enregistre pas la licence signée dans les préférences de l’appareil.

## Émettre une licence

Conserver la clé privée Ed25519 dans un dossier privé hors de Git et ne publier que la clé publique. Les anciens générateurs `keygen.py` et `DocPocket_Keygen.html` produisent des licences historiques qui ne donnent pas accès à Supabase avec ce parcours.

```powershell
node '.\Keygen Administrateur\licences.mjs' issue '<clé-privée.pem>' '<nom>' '<prénom>' '<numéro-ordre>' '<date-AAAA-MM-JJ>' '<identifiant-cabinet-existant>'
```

Pour un cabinet existant, renseigner l’identifiant exact de `cabinet_stock.cabinet_id` afin de retrouver le même stock. Pour un nouveau cabinet, omettre cet argument. Le programme produit alors un identifiant stable à partir du numéro d’ordre. Transmettre la licence au titulaire par un canal privé.

## Mettre le service en production

1. Configurer le secret Supabase `DOCPOCKET_LICENSE_PUBLIC_KEY` avec la clé publique SPKI encodée en Base64 URL produite par `init`.
2. Appliquer `supabase/doctor_licenses.sql` après `cabinet_access.sql`. La migration conserve les stocks et crée un secret stable dans un schéma privé. Elle exige ensuite une licence valide pour le rôle médecin. Si un compte médecin occupe déjà le cabinet, vérifier son rattachement avant toute reprise.
3. Déployer la fonction `activate-doctor` depuis `supabase/functions`. La fonction vérifie côté serveur la première demande, reçue avant toute session Auth.
4. Valider l’activation avec une licence pilote et vérifier le stock retourné avant de publier les clients qui imposent la nouvelle licence.

Le contrôle automatisé de la signature se lance avec `node --test supabase/functions/activate-doctor/license.test.mjs`. Le test SQL `supabase/doctor_licenses_test.sql` utilise des données fictives dans une transaction annulée.
