-- Migration: Remote Control Felder an tables-Tabelle
-- Dateiname anpassen an euer Schema, z.B. migrations/020_remote_control.sql

ALTER TABLE tables ADD COLUMN remote_control_password  TEXT;
ALTER TABLE tables ADD COLUMN remote_control_bridge_id TEXT;
