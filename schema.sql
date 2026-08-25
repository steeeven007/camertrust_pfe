-- =============================================================================
-- CamerTrust — Schéma PostgreSQL complet
-- Projet de Fin d'Études · SUP'PTIC · Promotion 2023-2026
-- =============================================================================

-- Extension UUID (nécessaire pour gen_random_uuid())
CREATE EXTENSION IF NOT EXISTS "pgcrypto";

-- =============================================================================
-- TABLE 1 : users
-- Représente un abonné Mobile Money (MTN MoMo / Orange Money)
-- =============================================================================
CREATE TABLE IF NOT EXISTS users (
    id              VARCHAR(20) PRIMARY KEY,     -- Numéro de téléphone (ex: 6XXXXXXXX)
    full_name       VARCHAR(100),
    operator        VARCHAR(10) NOT NULL DEFAULT 'UNKNOWN', -- 'MTN', 'ORANGE', 'CAMTEL'
    kyc_status      VARCHAR(20) NOT NULL DEFAULT 'UNVERIFIED',
                    -- 'UNVERIFIED' | 'VERIFIED' | 'BLOCKED' | 'SUSPENDED'
    account_balance DECIMAL(15,2) NOT NULL DEFAULT 0.00,
    region          VARCHAR(50),                 -- Région Cameroun (Centre, Littoral…)
    city            VARCHAR(50),
    risk_score      DECIMAL(5,2) DEFAULT 0.00,   -- Score de risque global (0-100)
    risk_level      VARCHAR(10) DEFAULT 'LOW',   -- 'LOW' | 'MEDIUM' | 'HIGH' | 'CRITICAL'
    total_tx_count  INTEGER DEFAULT 0,           -- Compteur cumulé transactions
    total_tx_amount DECIMAL(15,2) DEFAULT 0.00,  -- Volume cumulé FCFA
    is_sim_swapped  BOOLEAN DEFAULT FALSE,        -- Flag SIM Swap détecté
    sim_swap_date   TIMESTAMPTZ,
    registered_at   TIMESTAMPTZ DEFAULT NOW(),
    last_activity   TIMESTAMPTZ DEFAULT NOW(),
    metadata        JSONB DEFAULT '{}'::jsonb,   -- Infos supplémentaires KYC

    CONSTRAINT chk_kyc_status
        CHECK (kyc_status IN ('UNVERIFIED','VERIFIED','BLOCKED','SUSPENDED')),
    CONSTRAINT chk_risk_level
        CHECK (risk_level IN ('LOW','MEDIUM','HIGH','CRITICAL')),
    CONSTRAINT chk_balance_positive
        CHECK (account_balance >= 0)
);

CREATE INDEX idx_users_operator    ON users(operator);
CREATE INDEX idx_users_kyc_status  ON users(kyc_status);
CREATE INDEX idx_users_risk_level  ON users(risk_level);
CREATE INDEX idx_users_risk_score  ON users(risk_score DESC);

COMMENT ON TABLE users IS
    'Abonnés Mobile Money Cameroun. risk_score calculé hors-ligne par le pipeline ML.';

-- =============================================================================
-- TABLE 2 : transactions
-- Source de vérité : chaque transaction analysée par CamerTrust
-- =============================================================================
CREATE TABLE IF NOT EXISTS transactions (
    id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id          VARCHAR(20) NOT NULL,
    recipient_id     VARCHAR(20) NOT NULL,
    transaction_type VARCHAR(20) NOT NULL,
                     -- 'TRANSFER' | 'CASH_OUT' | 'CASH_IN' | 'PAYMENT' | 'DEBIT'
    amount           DECIMAL(15,2) NOT NULL,
    currency         VARCHAR(3) NOT NULL DEFAULT 'XAF',
    old_balance      DECIMAL(15,2),              -- Solde émetteur avant tx
    new_balance      DECIMAL(15,2),              -- Solde émetteur après tx
    old_balance_dest DECIMAL(15,2),              -- Solde destinataire avant tx
    new_balance_dest DECIMAL(15,2),              -- Solde destinataire après tx
    status           VARCHAR(20) NOT NULL DEFAULT 'PENDING',
                     -- 'PENDING' | 'COMPLETED' | 'FAILED' | 'BLOCKED' | 'FLAGGED'
    failure_reason   TEXT,

    -- Contexte étendu (flexible, sans migration)
    context          JSONB NOT NULL DEFAULT '{}'::jsonb,
    /*
      Exemples de champs dans context :
      {
        "device_id": "abc123",
        "ip_address": "192.168.1.1",
        "gps_lat": 3.848,
        "gps_lon": 11.502,
        "network_type": "4G",
        "agent_id": "AGT_0012",
        "step": 1,
        "hour_of_day": 3,
        "day_of_week": "MONDAY",
        "is_night": true,
        "is_weekend": false
      }
    */

    created_at       TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at       TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    CONSTRAINT fk_tx_user
        FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE,
    CONSTRAINT chk_tx_type
        CHECK (transaction_type IN ('TRANSFER','CASH_OUT','CASH_IN','PAYMENT','DEBIT')),
    CONSTRAINT chk_tx_status
        CHECK (status IN ('PENDING','COMPLETED','FAILED','BLOCKED','FLAGGED')),
    CONSTRAINT chk_amount_positive
        CHECK (amount > 0)
);

-- Index critiques pour les requêtes de vélocité temps réel
CREATE INDEX idx_tx_user_time      ON transactions(user_id, created_at DESC);
CREATE INDEX idx_tx_recipient_time ON transactions(recipient_id, created_at DESC);
CREATE INDEX idx_tx_status         ON transactions(status);
CREATE INDEX idx_tx_created        ON transactions(created_at DESC);
CREATE INDEX idx_tx_amount         ON transactions(amount DESC);
CREATE INDEX idx_tx_type           ON transactions(transaction_type);
CREATE INDEX idx_tx_context        ON transactions USING GIN (context);

COMMENT ON TABLE transactions IS
    'Source de vérité. Chaque transaction Mobile Money soumise à CamerTrust.';

-- =============================================================================
-- TABLE 3 : predictions
-- Résultat ML + boucle de feedback terrain
-- =============================================================================
CREATE TABLE IF NOT EXISTS predictions (
    id                  BIGSERIAL PRIMARY KEY,
    transaction_id      UUID NOT NULL UNIQUE,    -- 1 prédiction max par transaction
    model_version       VARCHAR(30) NOT NULL DEFAULT 'v1.0',
    fraud_score         DECIMAL(6,5) NOT NULL,   -- Probabilité brute ex: 0.87320
    threshold_used      DECIMAL(6,5) NOT NULL DEFAULT 0.50000,
    is_fraud_predicted  BOOLEAN NOT NULL,        -- score > threshold
    action_taken        VARCHAR(20) NOT NULL,
                        -- 'ALLOWED' | 'BLOCKED' | 'FLAGGED' | 'MANUAL_REVIEW'
    fraud_type_detected VARCHAR(30),             -- 'SIM_SWAP' | 'NOCTURNAL' | 'MULE' | 'UNKNOWN'
    latency_ms          INTEGER,                 -- Temps de réponse modèle (ms)
    features_used       JSONB,                   -- Features envoyées au modèle (audit)
    raw_payload         JSONB,                   -- Requête brute complète (audit)

    -- ── Boucle de feedback (clé pour la soutenance) ──────────────────────────
    -- NULL = pas encore validé | TRUE = fraude confirmée | FALSE = faux positif
    is_confirmed_fraud  BOOLEAN DEFAULT NULL,
    reviewed_by         VARCHAR(50),             -- ID agent ou 'AUTO_VALIDATED'
    review_notes        TEXT,                    -- ex: "Faux positif, commerçant habituel"
    reviewed_at         TIMESTAMPTZ,

    created_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    CONSTRAINT fk_pred_transaction
        FOREIGN KEY (transaction_id) REFERENCES transactions(id) ON DELETE CASCADE,
    CONSTRAINT chk_fraud_score
        CHECK (fraud_score >= 0 AND fraud_score <= 1),
    CONSTRAINT chk_action_taken
        CHECK (action_taken IN ('ALLOWED','BLOCKED','FLAGGED','MANUAL_REVIEW'))
);

CREATE INDEX idx_pred_transaction  ON predictions(transaction_id);
CREATE INDEX idx_pred_score        ON predictions(fraud_score DESC);
CREATE INDEX idx_pred_created      ON predictions(created_at DESC);
CREATE INDEX idx_pred_confirmed    ON predictions(is_confirmed_fraud)
    WHERE is_confirmed_fraud IS NOT NULL;
CREATE INDEX idx_pred_fraud_type   ON predictions(fraud_type_detected);
CREATE INDEX idx_pred_action       ON predictions(action_taken);

COMMENT ON TABLE predictions IS
    'Résultats ML par transaction. is_confirmed_fraud = boucle de feedback terrain.';

-- =============================================================================
-- TABLE 4 : alerts
-- Alertes générées et leur cycle de vie
-- =============================================================================
CREATE TABLE IF NOT EXISTS alerts (
    id              BIGSERIAL PRIMARY KEY,
    prediction_id   BIGINT NOT NULL,
    transaction_id  UUID NOT NULL,
    user_id         VARCHAR(20) NOT NULL,
    severity        VARCHAR(10) NOT NULL DEFAULT 'MEDIUM',
                    -- 'LOW' | 'MEDIUM' | 'HIGH' | 'CRITICAL'
    alert_type      VARCHAR(30) NOT NULL,
                    -- 'SIM_SWAP' | 'NOCTURNAL_TX' | 'HIGH_AMOUNT' | 'VELOCITY' | 'MULE_ACCOUNT'
    title           VARCHAR(200) NOT NULL,
    description     TEXT NOT NULL,
    fraud_score     DECIMAL(6,5) NOT NULL,
    amount          DECIMAL(15,2) NOT NULL,
    status          VARCHAR(20) NOT NULL DEFAULT 'OPEN',
                    -- 'OPEN' | 'UNDER_REVIEW' | 'RESOLVED' | 'DISMISSED'
    resolved_by     VARCHAR(50),
    resolved_at     TIMESTAMPTZ,
    resolution_note TEXT,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    CONSTRAINT fk_alert_prediction
        FOREIGN KEY (prediction_id) REFERENCES predictions(id) ON DELETE CASCADE,
    CONSTRAINT fk_alert_transaction
        FOREIGN KEY (transaction_id) REFERENCES transactions(id) ON DELETE CASCADE,
    CONSTRAINT chk_severity
        CHECK (severity IN ('LOW','MEDIUM','HIGH','CRITICAL')),
    CONSTRAINT chk_alert_status
        CHECK (status IN ('OPEN','UNDER_REVIEW','RESOLVED','DISMISSED'))
);

CREATE INDEX idx_alerts_user       ON alerts(user_id, created_at DESC);
CREATE INDEX idx_alerts_status     ON alerts(status);
CREATE INDEX idx_alerts_severity   ON alerts(severity);
CREATE INDEX idx_alerts_created    ON alerts(created_at DESC);

COMMENT ON TABLE alerts IS
    'Alertes générées pour chaque prédiction positive. Gestion du cycle de vie.';

-- =============================================================================
-- TABLE 5 : api_users (utilisateurs du dashboard CamerTrust)
-- Opérateurs et agents qui consultent le dashboard Streamlit via l'API
-- =============================================================================
CREATE TABLE IF NOT EXISTS api_users (
    id            SERIAL PRIMARY KEY,
    username      VARCHAR(50) NOT NULL UNIQUE,
    email         VARCHAR(100) UNIQUE,
    hashed_password VARCHAR(200) NOT NULL,
    full_name     VARCHAR(100),
    role          VARCHAR(20) NOT NULL DEFAULT 'ANALYST',
                  -- 'ADMIN' | 'ANALYST' | 'AGENT' | 'READONLY'
    is_active     BOOLEAN NOT NULL DEFAULT TRUE,
    operator      VARCHAR(20),                  -- 'MTN' | 'ORANGE' | 'BEAC' | 'ART'
    last_login    TIMESTAMPTZ,
    created_at    TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    CONSTRAINT chk_api_user_role
        CHECK (role IN ('ADMIN','ANALYST','AGENT','READONLY'))
);

CREATE INDEX idx_api_users_role   ON api_users(role);
CREATE INDEX idx_api_users_active ON api_users(is_active);

-- Insérer un admin par défaut (mot de passe à changer en production !)
-- Password hash = "camertrust2026" (bcrypt)
INSERT INTO api_users (username, email, hashed_password, full_name, role)
VALUES ('admin', 'admin@camertrust.cm',
        '$2b$12$placeholder_change_in_production_please', 'Administrateur CamerTrust', 'ADMIN')
ON CONFLICT (username) DO NOTHING;

-- =============================================================================
-- VUE 1 : velocity_metrics
-- Métriques de vélocité pour la feature engineering temps réel
-- =============================================================================
CREATE OR REPLACE VIEW velocity_metrics AS
SELECT
    user_id,
    COUNT(*)           FILTER (WHERE created_at > NOW() - INTERVAL '1 minute')  AS tx_count_1min,
    COUNT(*)           FILTER (WHERE created_at > NOW() - INTERVAL '5 minutes') AS tx_count_5min,
    COUNT(*)           FILTER (WHERE created_at > NOW() - INTERVAL '1 hour')    AS tx_count_1h,
    COUNT(*)           FILTER (WHERE created_at > NOW() - INTERVAL '24 hours')  AS tx_count_24h,
    SUM(amount)        FILTER (WHERE created_at > NOW() - INTERVAL '5 minutes') AS sum_amount_5min,
    SUM(amount)        FILTER (WHERE created_at > NOW() - INTERVAL '1 hour')    AS sum_amount_1h,
    MAX(amount)        FILTER (WHERE created_at > NOW() - INTERVAL '24 hours')  AS max_amount_24h,
    AVG(amount)        FILTER (WHERE created_at > NOW() - INTERVAL '30 days')   AS avg_amount_30d,
    MAX(created_at)                                                              AS last_tx_at
FROM transactions
WHERE status IN ('COMPLETED', 'PENDING')
GROUP BY user_id;

COMMENT ON VIEW velocity_metrics IS
    'Métriques de vélocité par utilisateur. Utilisée par l''API pour la feature engineering.';

-- =============================================================================
-- VUE 2 : fraud_dashboard_stats
-- Statistiques pour le dashboard Streamlit
-- =============================================================================
CREATE OR REPLACE VIEW fraud_dashboard_stats AS
SELECT
    DATE_TRUNC('hour', t.created_at)  AS hour_bucket,
    COUNT(t.id)                        AS total_transactions,
    COUNT(p.id)                        AS total_analyzed,
    SUM(CASE WHEN p.is_fraud_predicted THEN 1 ELSE 0 END) AS predicted_frauds,
    SUM(CASE WHEN p.is_confirmed_fraud THEN 1 ELSE 0 END) AS confirmed_frauds,
    SUM(CASE WHEN p.action_taken = 'BLOCKED' THEN 1 ELSE 0 END) AS blocked_count,
    AVG(p.fraud_score)                 AS avg_fraud_score,
    AVG(p.latency_ms)                  AS avg_latency_ms,
    SUM(t.amount)
        FILTER (WHERE p.is_fraud_predicted) AS flagged_amount_xaf
FROM transactions t
LEFT JOIN predictions p ON p.transaction_id = t.id
GROUP BY DATE_TRUNC('hour', t.created_at)
ORDER BY hour_bucket DESC;

COMMENT ON VIEW fraud_dashboard_stats IS
    'Agrégats horaires pour le dashboard Streamlit (page Accueil).';

-- =============================================================================
-- TRIGGER : updated_at automatique sur transactions
-- =============================================================================
CREATE OR REPLACE FUNCTION update_updated_at()
RETURNS TRIGGER AS $$
BEGIN
    NEW.updated_at = NOW();
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_transactions_updated_at
    BEFORE UPDATE ON transactions
    FOR EACH ROW EXECUTE FUNCTION update_updated_at();
