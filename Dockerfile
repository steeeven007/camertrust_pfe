FROM python:3.11-slim

# Métadonnées
LABEL maintainer="Equipe CamerTrust SUP'PTIC"
LABEL version="1.0.0"
LABEL description="CamerTrust API — Detection fraude Mobile Money Cameroun"

# Variables d'environnement
ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PORT=8000

# Répertoire de travail
WORKDIR /app

# Installer les dépendances système (psycopg2 a besoin de libpq)
RUN apt-get update && apt-get install -y --no-install-recommends \
    libpq-dev gcc curl && \
    apt-get clean && rm -rf /var/lib/apt/lists/*

# Copier et installer les dépendances Python
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

# Copier le code source
COPY . .

# Créer le dossier pour le modèle ML
RUN mkdir -p api/ml

# Port exposé
EXPOSE 8000

# Vérification de santé (Render.com l'utilise)
HEALTHCHECK --interval=30s --timeout=10s --start-period=10s --retries=3 \
    CMD curl -f http://localhost:8000/dashboard/health || exit 1

# Commande de démarrage
CMD ["uvicorn", "api.main:app", "--host", "0.0.0.0", "--port", "8000", "--workers", "2"]
