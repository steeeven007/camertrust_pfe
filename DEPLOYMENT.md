# CamerTrust — Guide de Déploiement
# Projet de Fin d'Études · SUP'PTIC · Promotion 2023-2026

## DÉMARRAGE RAPIDE EN LOCAL (5 minutes)

### Prérequis
- Python 3.11+
- Docker Desktop installé
- Git

### Étape 1 : Cloner et configurer
```bash
git clone https://github.com/VOTRE_EQUIPE/cameratrust-pfe.git
cd cameratrust-pfe

# Créer le fichier d'environnement
cp .env.example .env
# Modifier les valeurs dans .env si nécessaire
```

### Étape 2 : Démarrer avec Docker (recommandé)
```bash
# Démarrer PostgreSQL + API ensemble
docker-compose up --build

# L'API est disponible sur http://localhost:8000
# Documentation Swagger : http://localhost:8000/docs
```

### Étape 3 : Ou démarrer sans Docker (développement)
```bash
# Installer les dépendances
pip install -r requirements.txt

# Démarrer uniquement PostgreSQL avec Docker
docker run -d \
  -e POSTGRES_USER=camertrust \
  -e POSTGRES_PASSWORD=camertrust2026 \
  -e POSTGRES_DB=camertrust_db \
  -p 5432:5432 \
  postgres:15-alpine

# Mettre à jour .env avec l'URL de connexion locale
# DATABASE_URL=postgresql://camertrust:camertrust2026@localhost:5432/camertrust_db

# Démarrer l'API
uvicorn api.main:app --reload --host 0.0.0.0 --port 8000
```

---

## AJOUTER LE MODÈLE ML

```bash
# Copier votre fichier .pkl dans le dossier api/ml/
cp chemin/vers/pipeline_production.pkl api/ml/

# Redémarrer l'API
docker-compose restart api
# Vérifier : GET /dashboard/health → "model_loaded": true
```

---

## TESTER L'API

### Lancer les tests automatisés
```bash
pytest tests/ -v --tb=short
# Résultat attendu : tous les tests PASSED
```

### Test manuel — prédire une transaction
```bash
# 1. Obtenir un token JWT
curl -X POST http://localhost:8000/auth/token \
  -d "username=admin&password=camertrust2026"

# 2. Utiliser le token pour prédire
curl -X POST http://localhost:8000/predict \
  -H "Authorization: Bearer VOTRE_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{
    "user_id": "677123456",
    "recipient_id": "699987654",
    "transaction_type": "TRANSFER",
    "amount": 500000,
    "old_balance": 600000,
    "new_balance": 100000,
    "context": {"hour_of_day": 3, "is_night": true}
  }'

# 3. Consulter les alertes
curl -X GET "http://localhost:8000/alerts?open_only=true" \
  -H "Authorization: Bearer VOTRE_TOKEN"

# 4. Statistiques dashboard
curl -X GET "http://localhost:8000/dashboard/stats" \
  -H "Authorization: Bearer VOTRE_TOKEN"
```

---

## DÉPLOIEMENT SUR RENDER.COM (gratuit)

### Étape 1 : Créer la base de données
1. render.com → **New** → **PostgreSQL**
2. Nom : `camertrust-db`
3. Plan : **Free**
4. Copier la **Internal Database URL**

### Étape 2 : Créer le service Web
1. render.com → **New** → **Web Service**
2. Connecter votre repo GitHub
3. Paramètres :
   - **Build Command** : `pip install -r requirements.txt`
   - **Start Command** : `uvicorn api.main:app --host 0.0.0.0 --port $PORT`

### Étape 3 : Variables d'environnement sur Render
```
DATABASE_URL       = (Internal URL de l'étape 1)
SECRET_KEY         = camertrust-secret-production-2026
ALGORITHM          = HS256
MODEL_VERSION      = v1.0
FRAUD_THRESHOLD    = 0.50
DEBUG              = False
```

### Étape 4 : Vérifier le déploiement
```bash
curl https://VOTRE-APP.onrender.com/dashboard/health
# Résultat attendu : {"status": "healthy", ...}
```

---

## CONNECTER LE DASHBOARD STREAMLIT

Dans `dashboard/app.py`, mettre à jour l'URL de l'API :
```python
# .streamlit/secrets.toml
api_url = "https://VOTRE-APP.onrender.com"
api_token = "TOKEN_JWT_OBTENU_DEPUIS_/auth/token"
```

---

## ENDPOINTS DISPONIBLES

| Méthode | URL                           | Description                    |
|---------|-------------------------------|--------------------------------|
| POST    | /auth/token                   | Login → JWT                    |
| GET     | /auth/me                      | Profil utilisateur             |
| POST    | /predict                      | Analyser une transaction       |
| PATCH   | /predict/{id}/feedback        | Retour terrain                 |
| GET     | /transactions                 | Liste transactions             |
| GET     | /transactions/{id}            | Détail transaction             |
| GET     | /transactions/{id}/prediction | Prédiction liée                |
| GET     | /alerts                       | Liste alertes                  |
| GET     | /alerts/stats                 | Stats alertes                  |
| PATCH   | /alerts/{id}/resolve          | Résoudre une alerte            |
| GET     | /dashboard/health             | Santé API (sans auth)          |
| GET     | /dashboard/stats              | Métriques globales             |
| GET     | /dashboard/hourly             | Données horaires (graphiques)  |
| GET     | /dashboard/model              | Performance ML                 |
| GET     | /dashboard/velocity/{user_id} | Vélocité utilisateur           |
