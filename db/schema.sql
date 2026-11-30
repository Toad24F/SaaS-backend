-- Esquema de instalación nueva: autenticación, módulo 1 y fuentes de fase 3.
-- Requisitos vigentes de disponibilidad: docs/fase-3/spec-modulo-2.md y plan.md.
-- Instalacion NUEVA. No es una migracion de la base existente.
-- Objetivo: MariaDB 10.6+ / MySQL 8.0.16+ con InnoDB y CHECK habilitados.
-- No ejecutar con opciones que ignoren errores (por ejemplo, --force).
-- El nombre separado evita usar la base original citas_saas.
-- Si esta base ya existe, CREATE DATABASE falla: detener la importacion.
-- No se incluyen DROP, TRUNCATE, usuarios, contrasenas ni datos iniciales.
--
-- Incluye negocios, usuarios, licencias, catálogo, horarios, configuración y
-- fuentes de ocupación; los flujos de reserva se implementarán después.
-- Las tablas de autenticacion parten de las migraciones T15 a T18; el tramo
-- incremental de identidad de fase 2 se aplica al final de este script.
--
-- Este DDL no sustituye la autorizacion ni las transacciones del backend:
-- * Solo superadmin administra licencias, que siempre son anuales.
-- * Suspender/reactivar/renovar bloquea la fila de licencia y audita
--   dentro de la misma transaccion; repetir no debe duplicar tiempo.
-- * Alta, activacion y consumo de codigo son atomicos y de un solo uso.
-- * Login y cambios de contrasena coordinan el bloqueo de la cuenta.
-- * Roles, pertenencia y vigencia se revalidan en cada solicitud.
-- * Las citas y apartados de fase 3 ya conservan pertenencia e intervalos UTC;
--   la exclusion concurrente requiere los escritores reales de reservas.
--

SET NAMES utf8mb4;
SET SESSION time_zone = '+00:00';
SET SESSION sql_mode = 'STRICT_TRANS_TABLES,NO_ZERO_IN_DATE,NO_ZERO_DATE,ERROR_FOR_DIVISION_BY_ZERO,NO_ENGINE_SUBSTITUTION';

CREATE DATABASE citas_saas_auth
  CHARACTER SET utf8mb4
  COLLATE utf8mb4_unicode_ci;

USE citas_saas_auth;

-- 1. NEGOCIOS (tenant existente; RF-01, RF-02, RF-09, RF-30).
-- Sin estado activo/suspendido: la suspension reside en licencias.
CREATE TABLE negocios (
  id                INT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  nombre            VARCHAR(150) NOT NULL,
  slug              VARCHAR(100) NOT NULL,
  email_contacto    VARCHAR(150) NOT NULL,
  telefono_contacto VARCHAR(20) NULL,
  categoria         VARCHAR(100) NULL,
  mostrar_contacto_publico TINYINT(1) NOT NULL DEFAULT 0,
  activado_en       DATETIME(6) NULL,
  creado_en         DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  UNIQUE KEY uq_negocios_slug (slug),
  CONSTRAINT chk_negocios_activacion CHECK (
    activado_en IS NULL OR activado_en >= creado_en
  )
) ENGINE=InnoDB;

-- 2. USUARIOS (RF-03, RF-05 a RF-08, RF-13, RF-15, RF-19, RF-27).
-- El backend normaliza email con trim + minusculas antes de escribir.
-- Solo el primer admin puede reservar correo pendiente. Recepcion y superadmin
-- siempre requieren nombre, hash y activacion en la misma escritura.
-- activo es independiente de activado_en; desactivar no borra la cuenta.
-- admin_negocio_unico es calculada: no incluirla en INSERT/UPDATE.
CREATE TABLE usuarios (
  id                  INT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  negocio_id          INT UNSIGNED NULL,
  nombre              VARCHAR(150) NULL,
  email               VARCHAR(150) NOT NULL,
  password_hash       VARCHAR(255) NULL,
  rol                 ENUM('superadmin','admin_negocio','recepcionista') NOT NULL,
  activo              BOOLEAN NOT NULL DEFAULT TRUE,
  activado_en         DATETIME(6) NULL,
  creado_en           DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  admin_negocio_unico  INT UNSIGNED GENERATED ALWAYS AS (
    CASE WHEN rol = 'admin_negocio' THEN negocio_id ELSE NULL END
  ) STORED,
  nombre_negocio_unico VARCHAR(180) GENERATED ALWAYS AS (
    CASE WHEN negocio_id IS NOT NULL AND nombre IS NOT NULL
      THEN CONCAT(negocio_id, ':', LOWER(TRIM(nombre)))
      ELSE NULL
    END
  ) STORED,
  UNIQUE KEY uq_usuarios_email (email),
  UNIQUE KEY uq_usuario_admin_negocio (admin_negocio_unico),
  UNIQUE KEY uq_usuarios_negocio_nombre (nombre_negocio_unico),
  UNIQUE KEY uq_usuarios_negocio_id (negocio_id, id),
  CONSTRAINT fk_usuarios_negocio FOREIGN KEY (negocio_id) REFERENCES negocios(id),
  CONSTRAINT chk_usuarios_rol_negocio CHECK (
    (rol = 'superadmin' AND negocio_id IS NULL)
    OR (rol IN ('admin_negocio','recepcionista') AND negocio_id IS NOT NULL)
  ),
  CONSTRAINT chk_usuarios_email_normalizado CHECK (
    BINARY email = BINARY LOWER(TRIM(email)) AND CHAR_LENGTH(email) > 0
  ),
  CONSTRAINT chk_usuarios_activo CHECK (activo IN (0,1)),
  CONSTRAINT chk_usuarios_activacion CHECK (
    (rol = 'admin_negocio' AND activado_en IS NULL
      AND nombre IS NULL AND password_hash IS NULL)
    OR (
      activado_en IS NOT NULL
      AND nombre IS NOT NULL AND CHAR_LENGTH(TRIM(nombre)) > 0
      AND password_hash IS NOT NULL AND CHAR_LENGTH(password_hash) > 0
      AND activado_en >= creado_en
    )
  )
) ENGINE=InnoDB;

-- LICENCIAS (RF-02, RF-09, RF-14, RF-28 a RF-38).
-- Una licencia estrictamente anual por negocio, sin modalidad ni plan.
-- habilitada_en se establece al activar al primer administrador.
-- suspension_solicitada_en y bloqueo_programado_en representan las 48 horas de gracia.
-- congelada_en marca el bloqueo materializado; remanente_ms conserva tiempo desde ese límite.
-- suspendida_en se mantiene como compatibilidad de estado efectivo; version_vencimiento
-- identifica cambios del vencimiento para consumidores y auditoría.
CREATE TABLE licencias (
  id             INT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  negocio_id     INT UNSIGNED NOT NULL,
  habilitada_en  DATETIME(6) NULL,
  vence_en       DATETIME(6) NULL,
  suspendida_en  DATETIME(6) NULL,
  creado_en      DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  actualizado_en DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6)
                   ON UPDATE CURRENT_TIMESTAMP(6),
  -- Estas columnas se agregaron después en las migraciones; el orden refleja la instalación.
  suspension_solicitada_en DATETIME(6) NULL,
  bloqueo_programado_en DATETIME(6) NULL,
  congelada_en DATETIME(6) NULL,
  remanente_ms BIGINT UNSIGNED NULL,
  version_vencimiento INT UNSIGNED NOT NULL DEFAULT 0,
  UNIQUE KEY uq_licencias_negocio (negocio_id),
  UNIQUE KEY uq_licencias_negocio_id (negocio_id, id),
  INDEX idx_licencias_vencimiento (suspendida_en, vence_en),
  CONSTRAINT fk_licencias_negocio FOREIGN KEY (negocio_id) REFERENCES negocios(id),
  CONSTRAINT chk_licencias_vigencia CHECK (
    (habilitada_en IS NULL AND vence_en IS NULL)
    OR (
      habilitada_en IS NOT NULL AND vence_en IS NOT NULL
      AND vence_en > habilitada_en
    )
  ),
  CONSTRAINT chk_licencias_habilitacion CHECK (
    habilitada_en IS NULL OR habilitada_en >= creado_en
  ),
  CONSTRAINT chk_licencias_suspension CHECK (
    suspendida_en IS NULL OR (
      suspendida_en >= creado_en
      AND (
        habilitada_en IS NULL
        OR (
          suspendida_en >= habilitada_en
        )
      )
    )
  )
) ENGINE=InnoDB;

-- CODIGOS DE ACCESO (RF-08 a RF-14, RF-22 a RF-24).
-- Codigos aleatorios de alta entropia: guardar SHA-256 hexadecimal, no el valor
-- entregado. El backend establece 48 h para activacion y 30 min para recuperacion.
-- La FK compuesta impide asociar el destinatario a otro negocio.
-- El emisor puede ser el superadmin global; su rol/pertenencia se valida en API.
-- Reemitir primero invalida el anterior dentro de la misma transaccion.
-- Un codigo expirado se mantiene como historial; no se reactiva.
CREATE TABLE codigos_acceso (
  id                BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  negocio_id        INT UNSIGNED NOT NULL,
  usuario_id        INT UNSIGNED NOT NULL,
  emisor_usuario_id INT UNSIGNED NOT NULL,
  proposito         ENUM('activacion_admin','recuperacion') NOT NULL,
  codigo_hash       CHAR(64) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  emitido_en        DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  expira_en         DATETIME(6) NOT NULL,
  consumido_en      DATETIME(6) NULL,
  invalidado_en     DATETIME(6) NULL,
  vigente_unico     TINYINT GENERATED ALWAYS AS (
    CASE WHEN consumido_en IS NULL AND invalidado_en IS NULL THEN 1 ELSE NULL END
  ) STORED,
  UNIQUE KEY uq_codigos_hash (codigo_hash),
  UNIQUE KEY uq_codigos_cuenta_proposito (usuario_id, proposito, vigente_unico),
  INDEX idx_codigos_destinatario (negocio_id, usuario_id),
  INDEX idx_codigos_expiracion (expira_en),
  CONSTRAINT fk_codigos_destinatario
    FOREIGN KEY (negocio_id, usuario_id) REFERENCES usuarios(negocio_id, id),
  CONSTRAINT fk_codigos_emisor
    FOREIGN KEY (emisor_usuario_id) REFERENCES usuarios(id),
  CONSTRAINT chk_codigos_hash CHECK (
    CHAR_LENGTH(codigo_hash) = 64 AND codigo_hash NOT REGEXP '[^0-9a-f]'
  ),
  CONSTRAINT chk_codigos_expiracion CHECK (expira_en > emitido_en),
  CONSTRAINT chk_codigos_consumo CHECK (
    consumido_en IS NULL OR (
      consumido_en >= emitido_en AND consumido_en < expira_en
    )
  ),
  CONSTRAINT chk_codigos_invalidacion CHECK (
    invalidado_en IS NULL OR invalidado_en >= emitido_en
  ),
  CONSTRAINT chk_codigos_estado CHECK (
    consumido_en IS NULL OR invalidado_en IS NULL
  )
) ENGINE=InnoDB;

-- SESIONES (RF-15, RF-18 a RF-20, RF-24, RF-25).
-- El UUID identifica la sesion del JWT, pero no reemplaza su firma.
-- El negocio se obtiene desde usuarios: no se duplica un negocio_id manipulable.
-- Cerrar sesion marca revocada_en; cambiar/recuperar contrasena revoca todas.
CREATE TABLE sesiones (
  id          CHAR(36) CHARACTER SET ascii COLLATE ascii_bin PRIMARY KEY,
  usuario_id  INT UNSIGNED NOT NULL,
  creada_en   DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  expira_en   DATETIME(6) NOT NULL,
  revocada_en DATETIME(6) NULL,
  INDEX idx_sesiones_usuario (usuario_id, revocada_en, expira_en),
  INDEX idx_sesiones_expiracion (expira_en),
  CONSTRAINT fk_sesiones_usuario FOREIGN KEY (usuario_id) REFERENCES usuarios(id),
  CONSTRAINT chk_sesiones_expiracion CHECK (
    -- La sesión y el JWT vencen juntos después de una ventana fija de 12 horas.
    expira_en = DATE_ADD(creada_en, INTERVAL 12 HOUR)
  ),
  CONSTRAINT chk_sesiones_revocacion CHECK (
    revocada_en IS NULL OR revocada_en >= creada_en
  )
) ENGINE=InnoDB;

-- EVENTOS DE AUDITORIA (RF-35, RF-38).
-- actor_usuario_id puede ser superadmin; negocio_id describe el destino.
-- usuario_id y licencia_id opcionales son destinos dentro de ese negocio.
-- Un evento global puede indicar solo el actor, sin destinos de negocio.
-- operacion_id identifica el cambio logico para no duplicarlo en un reintento.
-- La API solo inserta/consulta eventos y filtra JSON con una lista permitida:
-- nunca contrasenas, hashes, codigos, tokens ni cuerpos completos de peticiones.
CREATE TABLE eventos_auditoria (
  id               BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  operacion_id     CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  actor_usuario_id INT UNSIGNED NOT NULL,
  negocio_id       INT UNSIGNED NULL,
  usuario_id       INT UNSIGNED NULL,
  licencia_id      INT UNSIGNED NULL,
  accion           VARCHAR(64) NOT NULL,
  ocurrido_en      DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  valores_antes    JSON NULL,
  valores_despues  JSON NULL,
  UNIQUE KEY uq_auditoria_operacion (operacion_id),
  INDEX idx_auditoria_negocio_fecha (negocio_id, ocurrido_en),
  INDEX idx_auditoria_actor_fecha (actor_usuario_id, ocurrido_en),
  CONSTRAINT fk_auditoria_actor FOREIGN KEY (actor_usuario_id) REFERENCES usuarios(id),
  CONSTRAINT fk_auditoria_negocio FOREIGN KEY (negocio_id) REFERENCES negocios(id),
  CONSTRAINT fk_auditoria_usuario
    FOREIGN KEY (negocio_id, usuario_id) REFERENCES usuarios(negocio_id, id),
  CONSTRAINT fk_auditoria_licencia
    FOREIGN KEY (negocio_id, licencia_id) REFERENCES licencias(negocio_id, id),
  CONSTRAINT chk_auditoria_destino CHECK (
    (usuario_id IS NULL AND licencia_id IS NULL) OR negocio_id IS NOT NULL
  ),
  CONSTRAINT chk_auditoria_accion CHECK (CHAR_LENGTH(TRIM(accion)) > 0)
) ENGINE=InnoDB;

-- LIMITES DE INTENTOS (RF-17).
-- Origen = IP canonica IPv4/IPv6; no confiar en cabeceras de proxy arbitrarias.
-- La misma fila cuenta login y validacion de codigos de forma conjunta.
-- El backend incrementa con bloqueo de fila: cinco intentos por minuto;
-- el sexto bloquea un minuto. Reiniciar el proceso no reinicia el contador.
CREATE TABLE limites_intentos (
  origen             VARCHAR(45) CHARACTER SET ascii COLLATE ascii_bin PRIMARY KEY,
  ventana_inicio     DATETIME(6) NOT NULL,
  intentos           INT UNSIGNED NOT NULL DEFAULT 0,
  bloqueado_hasta    DATETIME(6) NULL,
  INDEX idx_limites_ventana (ventana_inicio),
  INDEX idx_limites_bloqueo (bloqueado_hasta),
  CONSTRAINT chk_limites_origen CHECK (CHAR_LENGTH(TRIM(origen)) > 0),
  CONSTRAINT chk_limites_bloqueo CHECK (
    bloqueado_hasta IS NULL OR bloqueado_hasta >= ventana_inicio
  )
) ENGINE=InnoDB;

-- TABLAS ORIGINALES DE CITAS: conservadas sin cambios en esta entrega.
-- Sus indices de disponibilidad aceleran consultas, pero por si solos no
-- garantizan ausencia de empalmes ni pertenencia cruzada de todos los recursos.

-- 3. SUCURSALES
-- Por qué: soporta ubicaciones físicas por negocio, zona local y conteo de activas.
-- De dónde: Módulo 1, "Gestión Multi-Locación: Capacidad de registrar N cantidad de consultorios, clínicas o sucursales físicas
CREATE TABLE sucursales (
  id             INT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  negocio_id     INT UNSIGNED NOT NULL,
  nombre         VARCHAR(150) NOT NULL,
  direccion      VARCHAR(255) NOT NULL,
  telefono       VARCHAR(20)  NOT NULL,
  zona_horaria   VARCHAR(64) NOT NULL,
  url_google_maps VARCHAR(2048) NULL,
  notas_llegada  TEXT NULL, -- instrucciones para el cliente al llegar a la sucursal
  nombre_negocio_unico VARCHAR(180) GENERATED ALWAYS AS
    (CASE WHEN negocio_id IS NOT NULL AND nombre IS NOT NULL
      THEN CONCAT(negocio_id, ':', LOWER(TRIM(nombre))) ELSE NULL END) STORED,
  activo         BOOLEAN NOT NULL DEFAULT TRUE,
  creado_en      DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  CONSTRAINT fk_sucursales_negocio
    FOREIGN KEY (negocio_id) REFERENCES negocios(id) ON DELETE RESTRICT,
  UNIQUE KEY uq_sucursales_negocio_id (negocio_id, id),
  UNIQUE KEY uq_sucursales_negocio_nombre (nombre_negocio_unico),
  INDEX idx_sucursales_negocio_activo (negocio_id, activo),
  CONSTRAINT chk_sucursales_nombre CHECK (CHAR_LENGTH(TRIM(nombre)) > 0),
  CONSTRAINT chk_sucursales_direccion CHECK (CHAR_LENGTH(TRIM(direccion)) > 0),
  CONSTRAINT chk_sucursales_telefono CHECK (CHAR_LENGTH(TRIM(telefono)) > 0),
  CONSTRAINT chk_sucursales_zona CHECK (CHAR_LENGTH(TRIM(zona_horaria)) > 0)
) ENGINE=InnoDB;


-- 4. SERVICIOS (catálogo)
-- Por qué: cataloga lo que se ofrece, con duracion_minutos como campo obligatorio porque el motor de disponibilidad depende de ese dato para calcular espacios.
-- De dónde: Módulo 1, "Catálogo de Servicios: Registro de servicios... con su nombre, costo y, de forma obligatoria, duración estimada en minutos".
CREATE TABLE servicios (
  id                INT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  negocio_id        INT UNSIGNED NOT NULL,
  nombre            VARCHAR(150) NOT NULL,
  costo             DECIMAL(10,2) NOT NULL,
  duracion_minutos  INT UNSIGNED NOT NULL,
  activo            BOOLEAN NOT NULL DEFAULT TRUE,
  creado_en         DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  descripcion       TEXT NULL,
  creador_personal_id INT UNSIGNED NULL,
  nombre_negocio_unico VARCHAR(180) GENERATED ALWAYS AS
    (CASE WHEN negocio_id IS NOT NULL AND nombre IS NOT NULL
      THEN CONCAT(negocio_id, ':', LOWER(TRIM(nombre))) ELSE NULL END) STORED,
  CONSTRAINT fk_servicios_negocio
    FOREIGN KEY (negocio_id) REFERENCES negocios(id) ON DELETE RESTRICT,
  UNIQUE KEY uq_servicios_negocio_id (negocio_id, id),
  UNIQUE KEY uq_servicios_negocio_nombre (nombre_negocio_unico),
  INDEX idx_servicios_negocio_activo (negocio_id, activo),
  INDEX idx_servicios_creador (negocio_id, creador_personal_id),
  CONSTRAINT chk_servicios_nombre CHECK (CHAR_LENGTH(TRIM(nombre)) > 0),
  CONSTRAINT chk_servicios_costo CHECK (costo >= 0),
  CONSTRAINT chk_servicios_duracion CHECK (duracion_minutos > 0),
  CONSTRAINT chk_servicios_activo CHECK (activo IN (0, 1))
) ENGINE=InnoDB;


-- 5. PERSONAL (perfil de la cuenta Profesional)
-- La identidad y el acceso viven en usuarios; el perfil comparte su ID y representa relaciones operativas.
CREATE TABLE personal (
  id             INT UNSIGNED PRIMARY KEY,
  negocio_id     INT UNSIGNED NOT NULL,
  especialidad   VARCHAR(150) NULL,
  UNIQUE KEY uq_personal_negocio_id (negocio_id, id),
  CONSTRAINT fk_personal_negocio
    FOREIGN KEY (negocio_id) REFERENCES negocios(id) ON DELETE RESTRICT,
  CONSTRAINT fk_personal_usuario
    FOREIGN KEY (negocio_id, id) REFERENCES usuarios(negocio_id, id) ON DELETE RESTRICT
) ENGINE=InnoDB;

-- El autor se agrega tras crear personal para exigir que pertenezca al negocio del servicio.
ALTER TABLE servicios ADD CONSTRAINT fk_servicios_creador
  FOREIGN KEY (negocio_id, creador_personal_id)
  REFERENCES personal(negocio_id, id) ON DELETE RESTRICT;

-- Varias sucursales por perfil; la pertenencia se verifica en ambas claves compuestas.
CREATE TABLE personal_sucursales (
  negocio_id   INT UNSIGNED NOT NULL,
  personal_id  INT UNSIGNED NOT NULL,
  sucursal_id  INT UNSIGNED NOT NULL,
  activo       BOOLEAN NOT NULL DEFAULT TRUE,
  PRIMARY KEY (negocio_id, personal_id, sucursal_id),
  INDEX idx_ps_sucursal (negocio_id, sucursal_id),
  CONSTRAINT fk_ps_perfil FOREIGN KEY (negocio_id, personal_id)
    REFERENCES personal(negocio_id, id) ON DELETE RESTRICT,
  CONSTRAINT fk_ps_sucursal FOREIGN KEY (negocio_id, sucursal_id)
    REFERENCES sucursales(negocio_id, id) ON DELETE RESTRICT,
  CONSTRAINT chk_ps_activo CHECK (activo IN (0, 1))
) ENGINE=InnoDB;

-- Selecciones individuales futuras; el precio y el estado global siguen en servicios.
CREATE TABLE personal_servicios (
  negocio_id   INT UNSIGNED NOT NULL,
  personal_id  INT UNSIGNED NOT NULL,
  servicio_id  INT UNSIGNED NOT NULL,
  activo       BOOLEAN NOT NULL DEFAULT TRUE,
  PRIMARY KEY (negocio_id, personal_id, servicio_id),
  INDEX idx_pserv_servicio (negocio_id, servicio_id),
  CONSTRAINT fk_pserv_perfil FOREIGN KEY (negocio_id, personal_id)
    REFERENCES personal(negocio_id, id) ON DELETE RESTRICT,
  CONSTRAINT fk_pserv_servicio FOREIGN KEY (negocio_id, servicio_id)
    REFERENCES servicios(negocio_id, id) ON DELETE RESTRICT,
  CONSTRAINT chk_pserv_activo CHECK (activo IN (0, 1))
) ENGINE=InnoDB;

-- Una fila por combinación; las FKs exigen selección general y sucursal asignada.
-- El estado propio conserva la preferencia sin duplicar el estado efectivo calculado.
CREATE TABLE personal_servicios_sucursales (
  negocio_id INT UNSIGNED NOT NULL,
  personal_id INT UNSIGNED NOT NULL,
  sucursal_id INT UNSIGNED NOT NULL,
  servicio_id INT UNSIGNED NOT NULL,
  activo BOOLEAN NOT NULL DEFAULT TRUE,
  PRIMARY KEY (negocio_id, personal_id, sucursal_id, servicio_id),
  INDEX idx_pss_servicio (negocio_id, personal_id, servicio_id),
  CONSTRAINT fk_pss_asignacion FOREIGN KEY (negocio_id, personal_id, sucursal_id)
    REFERENCES personal_sucursales(negocio_id, personal_id, sucursal_id) ON DELETE RESTRICT,
  CONSTRAINT fk_pss_seleccion FOREIGN KEY (negocio_id, personal_id, servicio_id)
    REFERENCES personal_servicios(negocio_id, personal_id, servicio_id) ON DELETE RESTRICT,
  CONSTRAINT chk_pss_activo CHECK (activo IN (0, 1))
) ENGINE=InnoDB;


-- 6. HORARIOS DEL PERSONAL: minutos locales y borradores inactivos.
-- La sucursal informada debe ser una asignación de ese Profesional en ese negocio.
CREATE TABLE horarios_personal (
  id             INT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  negocio_id     INT UNSIGNED NOT NULL,
  personal_id    INT UNSIGNED NOT NULL,
  dia_semana     TINYINT UNSIGNED NOT NULL, -- 0=domingo ... 6=sábado
  orden          INT UNSIGNED NOT NULL DEFAULT 0,
  sucursal_id    INT UNSIGNED NULL,
  inicio_minutos INT UNSIGNED NULL,
  fin_minutos    INT UNSIGNED NULL,
  descanso_inicio_minutos INT UNSIGNED NULL,
  descanso_fin_minutos INT UNSIGNED NULL,
  activo         BOOLEAN NOT NULL DEFAULT FALSE,
  UNIQUE KEY uq_horarios_negocio_id (negocio_id, id),
  INDEX idx_horarios_personal_dia_orden (negocio_id, personal_id, dia_semana, orden),
  INDEX idx_horarios_asignacion (negocio_id, personal_id, sucursal_id),
  CONSTRAINT fk_horarios_personal FOREIGN KEY (negocio_id, personal_id)
    REFERENCES personal(negocio_id, id) ON DELETE RESTRICT,
  CONSTRAINT fk_horarios_asignacion FOREIGN KEY (negocio_id, personal_id, sucursal_id)
    REFERENCES personal_sucursales(negocio_id, personal_id, sucursal_id) ON DELETE RESTRICT,
  CONSTRAINT chk_horarios_dia CHECK (dia_semana BETWEEN 0 AND 6),
  CONSTRAINT chk_horarios_orden CHECK (orden >= 0),
  CONSTRAINT chk_horarios_activo CHECK (activo IN (0, 1)),
  CONSTRAINT chk_horarios_limites CHECK (
    (inicio_minutos IS NULL OR inicio_minutos BETWEEN 0 AND 1439)
    AND (fin_minutos IS NULL OR fin_minutos BETWEEN 1 AND 1440)
    AND (descanso_inicio_minutos IS NULL OR descanso_inicio_minutos BETWEEN 0 AND 1439)
    AND (descanso_fin_minutos IS NULL OR descanso_fin_minutos BETWEEN 1 AND 1440)),
  CONSTRAINT chk_horarios_pares CHECK (
    (inicio_minutos IS NULL OR fin_minutos IS NULL OR inicio_minutos < fin_minutos)
    AND (descanso_inicio_minutos IS NULL OR descanso_fin_minutos IS NULL
      OR descanso_inicio_minutos < descanso_fin_minutos)),
  CONSTRAINT chk_horarios_completos CHECK (activo = 0 OR (
    sucursal_id IS NOT NULL AND inicio_minutos IS NOT NULL AND fin_minutos IS NOT NULL
    AND inicio_minutos < fin_minutos
    AND ((descanso_inicio_minutos IS NULL AND descanso_fin_minutos IS NULL)
      OR (descanso_inicio_minutos IS NOT NULL AND descanso_fin_minutos IS NOT NULL
        AND descanso_inicio_minutos >= inicio_minutos
        AND descanso_inicio_minutos < descanso_fin_minutos
        AND descanso_fin_minutos <= fin_minutos))))
) ENGINE=InnoDB;

-- Una cabecera sin hijas reemplaza la fecha por un día sin atención.
CREATE TABLE excepciones_horario (
  id INT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  negocio_id INT UNSIGNED NOT NULL,
  personal_id INT UNSIGNED NOT NULL,
  sucursal_id INT UNSIGNED NOT NULL,
  fecha_local DATE NOT NULL,
  UNIQUE KEY uq_excepciones_negocio_id (negocio_id, id),
  UNIQUE KEY uq_excepciones_profesional_sucursal_fecha
    (negocio_id, personal_id, sucursal_id, fecha_local),
  CONSTRAINT fk_excepciones_personal FOREIGN KEY (negocio_id, personal_id)
    REFERENCES personal(negocio_id, id) ON DELETE RESTRICT,
  CONSTRAINT fk_excepciones_asignacion FOREIGN KEY (negocio_id, personal_id, sucursal_id)
    REFERENCES personal_sucursales(negocio_id, personal_id, sucursal_id) ON DELETE RESTRICT
) ENGINE=InnoDB;

CREATE TABLE franjas_excepcion_horario (
  id INT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  negocio_id INT UNSIGNED NOT NULL,
  excepcion_id INT UNSIGNED NOT NULL,
  orden INT UNSIGNED NOT NULL DEFAULT 0,
  inicio_minutos INT UNSIGNED NOT NULL,
  fin_minutos INT UNSIGNED NOT NULL,
  descanso_inicio_minutos INT UNSIGNED NULL,
  descanso_fin_minutos INT UNSIGNED NULL,
  INDEX idx_franjas_excepcion_orden (negocio_id, excepcion_id, orden),
  CONSTRAINT fk_franjas_excepcion FOREIGN KEY (negocio_id, excepcion_id)
    REFERENCES excepciones_horario(negocio_id, id) ON DELETE RESTRICT,
  CONSTRAINT chk_franjas_excepcion_orden CHECK (orden >= 0),
  CONSTRAINT chk_franjas_excepcion_intervalo CHECK (
    inicio_minutos BETWEEN 0 AND 1439 AND fin_minutos BETWEEN 1 AND 1440
    AND inicio_minutos < fin_minutos),
  CONSTRAINT chk_franjas_excepcion_descanso CHECK (
    (descanso_inicio_minutos IS NULL AND descanso_fin_minutos IS NULL)
    OR (descanso_inicio_minutos IS NOT NULL AND descanso_fin_minutos IS NOT NULL
      AND descanso_inicio_minutos >= inicio_minutos
      AND descanso_inicio_minutos < descanso_fin_minutos
      AND descanso_fin_minutos <= fin_minutos))
) ENGINE=InnoDB;

-- 7. BLOQUEOS DE HORARIO (T101-T105).
-- personal_id NULL afecta al equipo; sucursal_id NULL afecta a todas las sedes.
-- Ambas horas NULL incluyen cada día; con horas, el intervalo es continuo entre fechas.
CREATE TABLE bloqueos_horario (
  id INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  negocio_id INT UNSIGNED NOT NULL,
  personal_id INT UNSIGNED NULL,
  sucursal_id INT UNSIGNED NULL,
  creador_usuario_id INT UNSIGNED NOT NULL,
  tipo VARCHAR(30) NOT NULL,
  motivo VARCHAR(500) NOT NULL,
  fecha_inicio DATE NOT NULL,
  fecha_fin DATE NOT NULL,
  inicio_minutos INT UNSIGNED NULL,
  fin_minutos INT UNSIGNED NULL,
  creado_en DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  UNIQUE KEY uq_bloqueos_negocio_id (negocio_id, id),
  INDEX idx_bloqueos_profesional_fechas (negocio_id, personal_id, fecha_inicio, fecha_fin),
  INDEX idx_bloqueos_sucursal_fechas (negocio_id, sucursal_id, fecha_inicio, fecha_fin),
  CONSTRAINT fk_bloqueos_negocio FOREIGN KEY (negocio_id)
    REFERENCES negocios(id) ON DELETE RESTRICT,
  CONSTRAINT fk_bloqueos_personal FOREIGN KEY (negocio_id, personal_id)
    REFERENCES personal(negocio_id, id) ON DELETE RESTRICT,
  CONSTRAINT fk_bloqueos_sucursal FOREIGN KEY (negocio_id, sucursal_id)
    REFERENCES sucursales(negocio_id, id) ON DELETE RESTRICT,
  CONSTRAINT fk_bloqueos_creador FOREIGN KEY (negocio_id, creador_usuario_id)
    REFERENCES usuarios(negocio_id, id) ON DELETE RESTRICT,
  CONSTRAINT chk_bloqueos_tipo CHECK (tipo IN ('vacaciones','dia_festivo','emergencia')),
  CONSTRAINT chk_bloqueos_motivo CHECK (CHAR_LENGTH(TRIM(motivo)) > 0),
  CONSTRAINT chk_bloqueos_fechas CHECK (fecha_inicio <= fecha_fin),
  CONSTRAINT chk_bloqueos_horas CHECK (
    (inicio_minutos IS NULL AND fin_minutos IS NULL) OR
    (inicio_minutos BETWEEN 0 AND 1439 AND fin_minutos BETWEEN 1 AND 1440
      AND (fecha_inicio < fecha_fin OR inicio_minutos < fin_minutos)))
) ENGINE=InnoDB;


-- FASE 3, MÓDULO 2: configuración opcional por negocio.
-- La PK impide duplicados; leer valores efectivos no inserta una fila.
CREATE TABLE configuracion_agenda (
  negocio_id INT UNSIGNED NOT NULL,
  modo VARCHAR(20) NOT NULL DEFAULT 'ventana_libre',
  intervalo_minutos INT UNSIGNED NOT NULL DEFAULT 15,
  anticipacion_minutos INT UNSIGNED NOT NULL DEFAULT 15,
  dias_futuros INT UNSIGNED NOT NULL DEFAULT 60,
  creado_en DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  actualizado_en DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6)
    ON UPDATE CURRENT_TIMESTAMP(6),
  PRIMARY KEY (negocio_id),
  CONSTRAINT fk_configuracion_agenda_negocio FOREIGN KEY (negocio_id)
    REFERENCES negocios(id) ON DELETE RESTRICT,
  CONSTRAINT chk_agenda_modo CHECK (modo IN ('ventana_libre','agenda_compacta')),
  CONSTRAINT chk_agenda_intervalo CHECK (intervalo_minutos IN (5,10,15,20,30,60)),
  CONSTRAINT chk_agenda_anticipacion CHECK (anticipacion_minutos MOD 5 = 0)
) ENGINE=InnoDB;

-- 8. CLIENTES: base referencial; captura y consulta corresponden al módulo 3.
CREATE TABLE clientes (
  id INT UNSIGNED NOT NULL AUTO_INCREMENT,
  negocio_id INT UNSIGNED NOT NULL,
  nombre_completo VARCHAR(150) NOT NULL,
  telefono VARCHAR(16) NOT NULL,
  email VARCHAR(150) NULL,
  creado_en DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  PRIMARY KEY (id),
  UNIQUE KEY uq_clientes_negocio_id (negocio_id, id),
  -- El teléfono puede compartirse entre personas; sirve para buscar, no para identificar.
  INDEX idx_cliente_por_negocio_telefono (negocio_id, telefono),
  CONSTRAINT fk_clientes_negocio FOREIGN KEY (negocio_id)
    REFERENCES negocios(id) ON DELETE RESTRICT,
  CONSTRAINT chk_clientes_nombre CHECK (CHAR_LENGTH(TRIM(nombre_completo)) > 0),
  CONSTRAINT chk_clientes_telefono CHECK (telefono REGEXP '^([0-9]{10}|[+][1-9][0-9]{6,14})$')
) ENGINE=InnoDB;

-- 9. CITAS: inicio y fin UTC preservan la duración aceptada, incluso si cambia el servicio.
CREATE TABLE citas (
  id INT UNSIGNED NOT NULL AUTO_INCREMENT,
  negocio_id INT UNSIGNED NOT NULL,
  sucursal_id INT UNSIGNED NOT NULL,
  personal_id INT UNSIGNED NOT NULL,
  servicio_id INT UNSIGNED NOT NULL,
  cliente_id INT UNSIGNED NOT NULL,
  inicio_utc DATETIME(3) NOT NULL,
  fin_utc DATETIME(3) NOT NULL,
  zona_horaria_reserva VARCHAR(64) NOT NULL,
  estado ENUM('pendiente','confirmada','completada','cancelada','no_asistio')
    NOT NULL DEFAULT 'pendiente',
  motivo_consulta TEXT NULL,
  origen ENUM('portal_publico','manual') NOT NULL DEFAULT 'portal_publico',
  creado_en DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  -- La copia de lo aceptado se llena solo en reservas nuevas; el legado queda NULL.
  costo_aceptado DECIMAL(10,2) NULL,
  nombre_contacto VARCHAR(150) NULL,
  telefono_contacto VARCHAR(16) NULL,
  nombre_negocio VARCHAR(150) NULL,
  nombre_servicio VARCHAR(150) NULL,
  nombre_sucursal VARCHAR(150) NULL,
  nombre_profesional VARCHAR(150) NULL,
  PRIMARY KEY (id),
  UNIQUE KEY uq_citas_negocio_id (negocio_id, id),
  INDEX idx_citas_personal_inicio (negocio_id, personal_id, inicio_utc),
  INDEX idx_citas_sucursal_inicio (negocio_id, sucursal_id, inicio_utc),
  INDEX idx_citas_cliente (negocio_id, cliente_id),
  INDEX idx_citas_servicio (negocio_id, servicio_id),
  CONSTRAINT fk_citas_negocio FOREIGN KEY (negocio_id)
    REFERENCES negocios(id) ON DELETE RESTRICT,
  CONSTRAINT fk_citas_sucursal FOREIGN KEY (negocio_id, sucursal_id)
    REFERENCES sucursales(negocio_id, id) ON DELETE RESTRICT,
  CONSTRAINT fk_citas_personal FOREIGN KEY (negocio_id, personal_id)
    REFERENCES personal(negocio_id, id) ON DELETE RESTRICT,
  CONSTRAINT fk_citas_servicio FOREIGN KEY (negocio_id, servicio_id)
    REFERENCES servicios(negocio_id, id) ON DELETE RESTRICT,
  CONSTRAINT fk_citas_cliente FOREIGN KEY (negocio_id, cliente_id)
    REFERENCES clientes(negocio_id, id) ON DELETE RESTRICT,
  CONSTRAINT chk_citas_intervalo CHECK (fin_utc > inicio_utc),
  CONSTRAINT chk_citas_zona CHECK (CHAR_LENGTH(TRIM(zona_horaria_reserva)) > 0),
  CONSTRAINT chk_citas_costo_aceptado CHECK
    (costo_aceptado IS NULL OR costo_aceptado >= 0)
) ENGINE=InnoDB;

-- 10. APARTADOS: expirar o liberar deja de ocupar sin borrar el registro.
-- Solo se conserva el hash del titular; nunca un token utilizable.
CREATE TABLE bloqueos_temporales (
  id INT UNSIGNED NOT NULL AUTO_INCREMENT,
  negocio_id INT UNSIGNED NOT NULL,
  personal_id INT UNSIGNED NOT NULL,
  sucursal_id INT UNSIGNED NOT NULL,
  servicio_id INT UNSIGNED NOT NULL,
  inicio_utc DATETIME(3) NOT NULL,
  fin_utc DATETIME(3) NOT NULL,
  expira_en DATETIME(3) NOT NULL,
  liberado_en DATETIME(3) NULL,
  titular_hash CHAR(64) NOT NULL,
  creado_en DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  -- El contexto de portal es anulable para apartados creados antes de esta fase.
  costo_aceptado DECIMAL(10,2) NULL,
  zona_horaria_apartado VARCHAR(64) NULL,
  sesion_id INT UNSIGNED NULL,
  generacion BIGINT UNSIGNED NULL,
  operacion_id BIGINT UNSIGNED NULL,
  PRIMARY KEY (id),
  UNIQUE KEY uq_bt_negocio_id (negocio_id, id),
  INDEX idx_bt_personal_inicio (negocio_id, personal_id, inicio_utc),
  INDEX idx_bt_personal_expira (negocio_id, personal_id, expira_en),
  INDEX idx_bt_sucursal (negocio_id, sucursal_id),
  INDEX idx_bt_servicio (negocio_id, servicio_id),
  INDEX idx_bt_sesion (negocio_id, sesion_id),
  INDEX idx_bt_operacion (negocio_id, operacion_id),
  CONSTRAINT fk_bt_negocio FOREIGN KEY (negocio_id)
    REFERENCES negocios(id) ON DELETE RESTRICT,
  CONSTRAINT fk_bt_personal FOREIGN KEY (negocio_id, personal_id)
    REFERENCES personal(negocio_id, id) ON DELETE RESTRICT,
  CONSTRAINT fk_bt_sucursal FOREIGN KEY (negocio_id, sucursal_id)
    REFERENCES sucursales(negocio_id, id) ON DELETE RESTRICT,
  CONSTRAINT fk_bt_servicio FOREIGN KEY (negocio_id, servicio_id)
    REFERENCES servicios(negocio_id, id) ON DELETE RESTRICT,
  CONSTRAINT chk_bt_intervalo CHECK (fin_utc > inicio_utc),
  CONSTRAINT chk_bt_hash CHECK (CHAR_LENGTH(titular_hash) = 64),
  CONSTRAINT chk_bt_costo_aceptado CHECK
    (costo_aceptado IS NULL OR costo_aceptado >= 0)
) ENGINE=InnoDB;

-- FASE 4, MÓDULO 3: la sesión anónima conserva solo el hash de titular,
-- su generación y el puntero al apartado concedido en el mismo negocio.
CREATE TABLE sesiones_reserva_publica (
  id INT UNSIGNED NOT NULL AUTO_INCREMENT,
  negocio_id INT UNSIGNED NOT NULL,
  titular_hash CHAR(64) NOT NULL,
  generacion BIGINT UNSIGNED NOT NULL DEFAULT 0,
  apartado_actual_id INT UNSIGNED NULL,
  creado_en DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  actualizado_en DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6)
    ON UPDATE CURRENT_TIMESTAMP(6),
  PRIMARY KEY (id),
  UNIQUE KEY uq_srp_negocio_id (negocio_id, id),
  UNIQUE KEY uq_srp_negocio_hash (negocio_id, titular_hash),
  INDEX idx_srp_apartado (negocio_id, apartado_actual_id),
  CONSTRAINT fk_srp_negocio FOREIGN KEY (negocio_id)
    REFERENCES negocios(id) ON DELETE RESTRICT,
  CONSTRAINT chk_srp_hash CHECK (CHAR_LENGTH(titular_hash) = 64)
) ENGINE=InnoDB;

-- Cada clave deduplica una selección dentro de su sesión. El apartado
-- resultante puede ser NULL mientras la operación está preparada.
CREATE TABLE operaciones_apartado (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  negocio_id INT UNSIGNED NOT NULL,
  sesion_id INT UNSIGNED NOT NULL,
  clave VARCHAR(64) NOT NULL,
  generacion BIGINT UNSIGNED NOT NULL,
  seleccion_hash CHAR(64) NOT NULL,
  personal_id INT UNSIGNED NOT NULL,
  sucursal_id INT UNSIGNED NOT NULL,
  servicio_id INT UNSIGNED NOT NULL,
  fecha_local DATE NOT NULL,
  hora_inicio TIME(0) NOT NULL,
  estado ENUM('preparada','concedida','rechazada','sustituida')
    NOT NULL DEFAULT 'preparada',
  apartado_id INT UNSIGNED NULL,
  causa_publica VARCHAR(64) NULL,
  creado_en DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  actualizado_en DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6)
    ON UPDATE CURRENT_TIMESTAMP(6),
  PRIMARY KEY (id),
  UNIQUE KEY uq_oa_negocio_id (negocio_id, id),
  UNIQUE KEY uq_oa_sesion_clave (negocio_id, sesion_id, clave),
  INDEX idx_oa_apartado (negocio_id, apartado_id),
  CONSTRAINT fk_oa_sesion FOREIGN KEY (negocio_id, sesion_id)
    REFERENCES sesiones_reserva_publica(negocio_id, id) ON DELETE RESTRICT,
  CONSTRAINT chk_oa_seleccion_hash CHECK (CHAR_LENGTH(seleccion_hash) = 64)
) ENGINE=InnoDB;

-- El intento conserva el resultado de registro y permite recuperar un
-- envío incierto con su clave, sin usar teléfono como identidad.
CREATE TABLE intentos_reserva_publica (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  negocio_id INT UNSIGNED NOT NULL,
  sesion_id INT UNSIGNED NOT NULL,
  clave VARCHAR(64) NOT NULL,
  apartado_id INT UNSIGNED NOT NULL,
  formulario_hash CHAR(64) NULL,
  estado ENUM('preparado','registrado','no_registrado')
    NOT NULL DEFAULT 'preparado',
  causa_publica VARCHAR(64) NULL,
  cita_id INT UNSIGNED NULL,
  creado_en DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  actualizado_en DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6)
    ON UPDATE CURRENT_TIMESTAMP(6),
  PRIMARY KEY (id),
  UNIQUE KEY uq_irp_negocio_id (negocio_id, id),
  UNIQUE KEY uq_irp_sesion_clave (negocio_id, sesion_id, clave),
  UNIQUE KEY uq_irp_cita (negocio_id, cita_id),
  INDEX idx_irp_apartado (negocio_id, apartado_id),
  CONSTRAINT fk_irp_sesion FOREIGN KEY (negocio_id, sesion_id)
    REFERENCES sesiones_reserva_publica(negocio_id, id) ON DELETE RESTRICT,
  CONSTRAINT chk_irp_formulario_hash CHECK
    (formulario_hash IS NULL OR CHAR_LENGTH(formulario_hash) = 64)
) ENGINE=InnoDB;

-- Las FKs compuestas se agregan tras crear las tablas para cerrar el ciclo
-- sesión → apartado → operación sin permitir referencias entre negocios.
ALTER TABLE sesiones_reserva_publica
  ADD CONSTRAINT fk_srp_apartado FOREIGN KEY (negocio_id, apartado_actual_id)
    REFERENCES bloqueos_temporales(negocio_id, id) ON DELETE RESTRICT;
ALTER TABLE operaciones_apartado
  ADD CONSTRAINT fk_oa_personal FOREIGN KEY (negocio_id, personal_id)
    REFERENCES personal(negocio_id, id) ON DELETE RESTRICT,
  ADD CONSTRAINT fk_oa_sucursal FOREIGN KEY (negocio_id, sucursal_id)
    REFERENCES sucursales(negocio_id, id) ON DELETE RESTRICT,
  ADD CONSTRAINT fk_oa_servicio FOREIGN KEY (negocio_id, servicio_id)
    REFERENCES servicios(negocio_id, id) ON DELETE RESTRICT,
  ADD CONSTRAINT fk_oa_apartado FOREIGN KEY (negocio_id, apartado_id)
    REFERENCES bloqueos_temporales(negocio_id, id) ON DELETE RESTRICT;
ALTER TABLE bloqueos_temporales
  ADD CONSTRAINT fk_bt_sesion FOREIGN KEY (negocio_id, sesion_id)
    REFERENCES sesiones_reserva_publica(negocio_id, id) ON DELETE RESTRICT,
  ADD CONSTRAINT fk_bt_operacion FOREIGN KEY (negocio_id, operacion_id)
    REFERENCES operaciones_apartado(negocio_id, id) ON DELETE RESTRICT;
ALTER TABLE intentos_reserva_publica
  ADD CONSTRAINT fk_irp_apartado FOREIGN KEY (negocio_id, apartado_id)
    REFERENCES bloqueos_temporales(negocio_id, id) ON DELETE RESTRICT,
  ADD CONSTRAINT fk_irp_cita FOREIGN KEY (negocio_id, cita_id)
    REFERENCES citas(negocio_id, id) ON DELETE RESTRICT;

-- 11. NOTIFICACIONES WHATSAPP (bitácora de envíos)
-- -Por qué: es una bitácora de envíos (no solo un campo booleano) porque hay que distinguir el tipo de mensaje 
-- y guardar la respuesta de la API para poder auditar fallos.
-- De dónde: Módulo 5, Notificaciones por WhatsApp: 1. Mensaje de confirmación inmediata al agendar. 
-- 2. Mensaje de recordatorio previo a la cita el tipo enum tiene esos dos valores exactos.
CREATE TABLE notificaciones_whatsapp (
  id             INT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  negocio_id     INT UNSIGNED NOT NULL,
  cita_id        INT UNSIGNED NOT NULL,
  tipo           ENUM('confirmacion','recordatorio') NOT NULL,
  estado_envio   ENUM('pendiente','enviado','fallido') NOT NULL DEFAULT 'pendiente',
  respuesta_api  TEXT NULL,
  enviado_en     TIMESTAMP NULL,
  creado_en      TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  CONSTRAINT fk_nw_negocio FOREIGN KEY (negocio_id) REFERENCES negocios(id) ON DELETE CASCADE,
  CONSTRAINT fk_nw_cita    FOREIGN KEY (cita_id)    REFERENCES citas(id)    ON DELETE CASCADE,
  INDEX idx_nw_negocio (negocio_id)
) ENGINE=InnoDB;

-- FASE 2, MODULO 1: IDENTIDAD PENDIENTE (M1-T011 a M1-T013).
-- Estas sentencias reproducen el resultado de la migracion incremental nueva;
-- RFC y destinatario siguen anulables hasta sustituir el alta historica.
ALTER TABLE negocios
  ADD COLUMN rfc VARCHAR(13) NULL,
  ADD COLUMN correo_administrador VARCHAR(150) NULL,
  ADD COLUMN limite_sucursales_activas INT UNSIGNED NOT NULL DEFAULT 1,
  ADD CONSTRAINT chk_negocios_cupo CHECK (limite_sucursales_activas >= 1),
  ADD CONSTRAINT chk_negocios_rfc CHECK (rfc IS NULL OR CHAR_LENGTH(TRIM(rfc)) > 0),
  ADD CONSTRAINT chk_negocios_correo_administrador CHECK (
    correo_administrador IS NULL OR (
      BINARY correo_administrador = BINARY LOWER(TRIM(correo_administrador))
      AND CHAR_LENGTH(correo_administrador) > 0
    )
  );

-- La invitacion pendiente existe sin usuario ni credenciales incompletas.
CREATE TABLE altas_administrador (
  id INT UNSIGNED NOT NULL AUTO_INCREMENT,
  negocio_id INT UNSIGNED NOT NULL,
  correo VARCHAR(150) NOT NULL,
  estado ENUM('pendiente','activada') NOT NULL DEFAULT 'pendiente',
  usuario_creado_id INT UNSIGNED NULL,
  creado_en DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  activado_en DATETIME(6) NULL,
  PRIMARY KEY (id),
  UNIQUE KEY uq_altas_administrador_negocio (negocio_id),
  UNIQUE KEY uq_altas_administrador_negocio_id (negocio_id, id),
  CONSTRAINT fk_altas_negocio FOREIGN KEY (negocio_id) REFERENCES negocios(id),
  CONSTRAINT fk_altas_usuario FOREIGN KEY (negocio_id, usuario_creado_id)
    REFERENCES usuarios(negocio_id, id),
  CONSTRAINT chk_altas_correo CHECK (
    BINARY correo = BINARY LOWER(TRIM(correo)) AND CHAR_LENGTH(correo) > 0
  ),
  CONSTRAINT chk_altas_estado CHECK (
    (estado = 'pendiente' AND usuario_creado_id IS NULL AND activado_en IS NULL)
    OR (estado = 'activada' AND usuario_creado_id IS NOT NULL
      AND activado_en IS NOT NULL AND activado_en >= creado_en)
  )
) ENGINE=InnoDB;

-- El correo tiene un titular exclusivo; las altas de cuentas existentes se
-- conectaran a esta autoridad comun en M1-T017 y M1-T018.
CREATE TABLE correos_acceso (
  id INT UNSIGNED NOT NULL AUTO_INCREMENT,
  correo VARCHAR(150) NOT NULL,
  alta_administrador_id INT UNSIGNED NULL,
  usuario_id INT UNSIGNED NULL,
  creado_en DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  PRIMARY KEY (id),
  UNIQUE KEY uq_correos_acceso_correo (correo),
  UNIQUE KEY uq_correos_acceso_alta (alta_administrador_id),
  UNIQUE KEY uq_correos_acceso_usuario (usuario_id),
  CONSTRAINT fk_correos_acceso_alta FOREIGN KEY (alta_administrador_id)
    REFERENCES altas_administrador(id),
  CONSTRAINT fk_correos_acceso_usuario FOREIGN KEY (usuario_id)
    REFERENCES usuarios(id),
  CONSTRAINT chk_correos_acceso_correo CHECK (
    BINARY correo = BINARY LOWER(TRIM(correo)) AND CHAR_LENGTH(correo) > 0
  ),
  CONSTRAINT chk_correos_acceso_titular CHECK (
    (alta_administrador_id IS NOT NULL AND usuario_id IS NULL)
    OR (alta_administrador_id IS NULL AND usuario_id IS NOT NULL)
  )
) ENGINE=InnoDB;

-- FASE 2, MODULO 1: CUENTAS Y DESTINOS DE AUDITORIA (M1-T014 a M1-T016).
-- Aplica despues del tramo de identidad pendiente; el administrador historico
-- conserva su estado pendiente hasta reemplazar el alta en M1-T035.
ALTER TABLE usuarios DROP CONSTRAINT chk_usuarios_rol_negocio;
ALTER TABLE usuarios MODIFY COLUMN rol
  ENUM('superadmin','admin_negocio','recepcionista','profesional') NOT NULL;
ALTER TABLE usuarios ADD CONSTRAINT chk_usuarios_rol_negocio CHECK (
  (rol = 'superadmin' AND negocio_id IS NULL)
  OR (rol IN ('admin_negocio','recepcionista','profesional') AND negocio_id IS NOT NULL)
);
ALTER TABLE usuarios ADD UNIQUE KEY uq_usuarios_id_email (id, email);
ALTER TABLE altas_administrador ADD UNIQUE KEY uq_altas_id_correo (id, correo);
-- Las FKs compuestas impiden reservar un correo distinto al del titular.
ALTER TABLE correos_acceso
  ADD CONSTRAINT fk_correos_acceso_usuario_correo FOREIGN KEY (usuario_id, correo)
    REFERENCES usuarios(id, email),
  ADD CONSTRAINT fk_correos_acceso_alta_correo FOREIGN KEY (alta_administrador_id, correo)
    REFERENCES altas_administrador(id, correo);

ALTER TABLE eventos_auditoria DROP CONSTRAINT chk_auditoria_destino;
ALTER TABLE eventos_auditoria
  ADD COLUMN alta_administrador_id INT UNSIGNED NULL,
  ADD COLUMN recurso_tipo VARCHAR(32) NULL,
  ADD COLUMN recurso_id INT UNSIGNED NULL,
  ADD CONSTRAINT fk_auditoria_alta FOREIGN KEY (negocio_id, alta_administrador_id)
    REFERENCES altas_administrador(negocio_id, id),
  ADD CONSTRAINT chk_auditoria_destino CHECK (
    (usuario_id IS NULL AND licencia_id IS NULL AND alta_administrador_id IS NULL
      AND recurso_tipo IS NULL) OR negocio_id IS NOT NULL
  ),
  ADD CONSTRAINT chk_auditoria_recurso CHECK (
    (recurso_tipo IS NULL AND recurso_id IS NULL)
    OR (recurso_tipo IN ('sucursal','servicio','profesional','horario','bloqueo')
      AND recurso_id IS NOT NULL AND recurso_id > 0)
  );

-- FASE 2, MODULO 1: CODIGOS POR INVITACION Y CLAVE VERSIONADA (T020–T024).
-- El codigo utilizable se deriva fuera de MariaDB; solo se guarda su hash.
ALTER TABLE altas_administrador
  ADD COLUMN correo_version INT UNSIGNED NOT NULL DEFAULT 1,
  ADD CONSTRAINT chk_altas_correo_version CHECK (correo_version >= 1);
ALTER TABLE usuarios
  ADD COLUMN correo_version INT UNSIGNED NOT NULL DEFAULT 1,
  ADD CONSTRAINT chk_usuarios_correo_version CHECK (correo_version >= 1);
ALTER TABLE codigos_acceso DROP FOREIGN KEY fk_codigos_destinatario;
ALTER TABLE codigos_acceso
  MODIFY COLUMN usuario_id INT UNSIGNED NULL,
  ADD COLUMN alta_administrador_id INT UNSIGNED NULL,
  ADD COLUMN destinatario_version INT UNSIGNED NOT NULL DEFAULT 1,
  ADD COLUMN emision_id CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NULL,
  ADD COLUMN nonce CHAR(32) CHARACTER SET ascii COLLATE ascii_bin NULL,
  ADD COLUMN clave_version INT UNSIGNED NULL,
  ADD COLUMN correo_destinatario VARCHAR(150) NULL,
  ADD COLUMN legado_fase_1 BOOLEAN NOT NULL DEFAULT FALSE,
  ADD UNIQUE KEY uq_codigos_alta_proposito
    (alta_administrador_id, proposito, vigente_unico),
  ADD UNIQUE KEY uq_codigos_emision (emision_id),
  ADD INDEX idx_codigos_alta (negocio_id, alta_administrador_id),
  ADD CONSTRAINT fk_codigos_destinatario FOREIGN KEY (negocio_id, usuario_id)
    REFERENCES usuarios(negocio_id, id),
  ADD CONSTRAINT fk_codigos_alta FOREIGN KEY (negocio_id, alta_administrador_id)
    REFERENCES altas_administrador(negocio_id, id);
-- Se marca el respaldo histórico antes de comprobar los destinos nuevos.
UPDATE codigos_acceso SET legado_fase_1 = 1;
ALTER TABLE codigos_acceso
  ADD CONSTRAINT chk_codigos_destino CHECK (
    (proposito = 'activacion_admin' AND alta_administrador_id IS NOT NULL
      AND usuario_id IS NULL AND legado_fase_1 = 0)
    OR (proposito = 'recuperacion' AND usuario_id IS NOT NULL
      AND alta_administrador_id IS NULL)
    OR (proposito = 'activacion_admin' AND usuario_id IS NOT NULL
      AND alta_administrador_id IS NULL AND legado_fase_1 = 1)
  ),
  ADD CONSTRAINT chk_codigos_derivacion CHECK (
    (legado_fase_1 = 1 AND emision_id IS NULL AND nonce IS NULL
      AND clave_version IS NULL AND correo_destinatario IS NULL)
    OR (legado_fase_1 = 0 AND emision_id IS NOT NULL AND nonce IS NOT NULL
      AND clave_version IS NOT NULL AND correo_destinatario IS NOT NULL)
  ),
  ADD CONSTRAINT chk_codigos_version CHECK (destinatario_version >= 1
    AND (clave_version IS NULL OR clave_version >= 1)),
  ADD CONSTRAINT chk_codigos_correo CHECK (correo_destinatario IS NULL OR
    (BINARY correo_destinatario = BINARY LOWER(TRIM(correo_destinatario))
      AND CHAR_LENGTH(correo_destinatario) > 0));

-- FASE 2, MODULO 1: BANDEJA DURABLE DE CORREO (T025–T026).
-- Solo referencias y metadatos persistentes; el contenido del mensaje vive en memoria.
ALTER TABLE codigos_acceso
  ADD UNIQUE KEY uq_codigos_negocio_id (negocio_id, id);
CREATE TABLE envios_correo (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  negocio_id INT UNSIGNED NOT NULL,
  tipo ENUM('activacion_admin','recuperacion','aviso_vencimiento') NOT NULL,
  correo_destinatario VARCHAR(150) NOT NULL,
  clave_dedupe VARCHAR(160) NOT NULL,
  codigo_acceso_id BIGINT UNSIGNED NULL,
  licencia_id INT UNSIGNED NULL,
  version_vencimiento INT UNSIGNED NULL,
  estado ENUM('pendiente','tomado','enviado','fallido','descartado') NOT NULL DEFAULT 'pendiente',
  intentos INT UNSIGNED NOT NULL DEFAULT 0,
  proximo_intento_en DATETIME(6) NOT NULL,
  arrendamiento_id CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NULL,
  arrendado_hasta DATETIME(6) NULL,
  confirmado_en DATETIME(6) NULL,
  ultimo_error VARCHAR(255) NULL,
  creado_en DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  actualizado_en DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6) ON UPDATE CURRENT_TIMESTAMP(6),
  PRIMARY KEY (id),
  UNIQUE KEY uq_envios_clave_dedupe (clave_dedupe),
  INDEX idx_envios_trabajo (estado, proximo_intento_en, arrendado_hasta),
  INDEX idx_envios_codigo (negocio_id, codigo_acceso_id),
  INDEX idx_envios_licencia (negocio_id, licencia_id),
  CONSTRAINT fk_envios_negocio FOREIGN KEY (negocio_id) REFERENCES negocios(id),
  CONSTRAINT fk_envios_codigo FOREIGN KEY (negocio_id, codigo_acceso_id)
    REFERENCES codigos_acceso(negocio_id, id),
  CONSTRAINT fk_envios_licencia FOREIGN KEY (negocio_id, licencia_id)
    REFERENCES licencias(negocio_id, id),
  CONSTRAINT chk_envios_clave CHECK (
    BINARY clave_dedupe = BINARY TRIM(clave_dedupe) AND CHAR_LENGTH(clave_dedupe) > 0),
  CONSTRAINT chk_envios_correo CHECK (
    BINARY correo_destinatario = BINARY LOWER(TRIM(correo_destinatario))
    AND CHAR_LENGTH(correo_destinatario) > 0),
  CONSTRAINT chk_envios_referencia CHECK (
    (tipo IN ('activacion_admin','recuperacion') AND codigo_acceso_id IS NOT NULL
      AND licencia_id IS NULL AND version_vencimiento IS NULL)
    OR (tipo = 'aviso_vencimiento' AND codigo_acceso_id IS NULL
      AND licencia_id IS NOT NULL AND version_vencimiento >= 1)),
  CONSTRAINT chk_envios_intentos CHECK (intentos >= 0),
  CONSTRAINT chk_envios_arrendamiento CHECK (
    (estado = 'tomado' AND arrendamiento_id IS NOT NULL AND arrendado_hasta IS NOT NULL)
    OR (estado <> 'tomado' AND arrendamiento_id IS NULL AND arrendado_hasta IS NULL)),
  CONSTRAINT chk_envios_confirmacion CHECK (
    (estado = 'enviado' AND confirmado_en IS NOT NULL)
    OR (estado <> 'enviado' AND confirmado_en IS NULL))
) ENGINE=InnoDB;

-- ALA-T008–T009: límites iniciales por negocio y proyección pública de precios.
-- El consumo de cupos se deriva de usuarios; estos campos solo guardan máximos.
ALTER TABLE negocios
  ADD limite_profesionales_activos INT UNSIGNED NOT NULL DEFAULT 5,
  ADD limite_recepcionistas_activos INT UNSIGNED NOT NULL DEFAULT 3,
  ADD mostrar_precios_publicos TINYINT(1) NOT NULL DEFAULT 1,
  ADD CONSTRAINT chk_negocios_limite_profesionales CHECK (limite_profesionales_activos >= 1),
  ADD CONSTRAINT chk_negocios_limite_recepcionistas CHECK (limite_recepcionistas_activos >= 1),
  ADD CONSTRAINT chk_negocios_mostrar_precios CHECK (mostrar_precios_publicos IN (0, 1));

-- ALA-T010–T012: inhabilitar exige desactivar, pero conserva identidad y unicidad.
-- Personal hereda el estado de usuarios y no recibe una columna duplicada.
ALTER TABLE usuarios
  ADD inhabilitado_en DATETIME(6) NULL,
  ADD CONSTRAINT chk_usuarios_inhabilitado_inactivo
    CHECK (inhabilitado_en IS NULL OR activo = 0);
ALTER TABLE servicios
  ADD inhabilitado_en DATETIME(6) NULL,
  ADD CONSTRAINT chk_servicios_inhabilitado_inactivo
    CHECK (inhabilitado_en IS NULL OR activo = 0);
ALTER TABLE sucursales
  ADD inhabilitado_en DATETIME(6) NULL,
  ADD CONSTRAINT chk_sucursales_inhabilitado_inactivo
    CHECK (inhabilitado_en IS NULL OR activo = 0);

-- ALA-T013–T014: plazo anulable en licencias anteriores y ciclo independiente.
ALTER TABLE licencias
  ADD plazo_suspension_dias INT UNSIGNED NULL,
  ADD version_suspension INT UNSIGNED NOT NULL DEFAULT 0,
  ADD CONSTRAINT chk_licencias_plazo_suspension
    CHECK (plazo_suspension_dias IS NULL OR plazo_suspension_dias BETWEEN 0 AND 30);

-- ALA-T015–T016: cada clave identifica un resultado reducido de una licencia.
-- Actor y pertenencia se fijan con FK; el servicio validará el rol superadmin.
CREATE TABLE operaciones_licencia (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  negocio_id INT UNSIGNED NOT NULL,
  licencia_id INT UNSIGNED NOT NULL,
  actor_id INT UNSIGNED NOT NULL,
  clave VARCHAR(64) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  accion ENUM('suspender','reactivar','renovar') NOT NULL,
  parametros_hash CHAR(64) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  resultado_reducido TEXT NOT NULL,
  creado_en DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  PRIMARY KEY (id),
  UNIQUE KEY uq_operaciones_licencia_clave (negocio_id,licencia_id,clave),
  UNIQUE KEY uq_operaciones_licencia_referencia (negocio_id,licencia_id,id),
  INDEX idx_operaciones_licencia_actor (actor_id),
  CONSTRAINT fk_operaciones_licencia_licencia FOREIGN KEY (negocio_id,licencia_id)
    REFERENCES licencias(negocio_id,id),
  CONSTRAINT fk_operaciones_licencia_actor FOREIGN KEY (actor_id)
    REFERENCES usuarios(id),
  CONSTRAINT chk_operaciones_licencia_clave CHECK (
    CHAR_LENGTH(clave) BETWEEN 16 AND 64 AND BINARY clave = BINARY TRIM(clave)),
  CONSTRAINT chk_operaciones_licencia_hash CHECK (CHAR_LENGTH(parametros_hash) = 64),
  CONSTRAINT chk_operaciones_licencia_resultado CHECK (JSON_VALID(resultado_reducido))
) ENGINE=InnoDB;

-- ALA-T017–T018: conservar el aviso viejo; los nuevos usan versión, ciclo u operación.
ALTER TABLE envios_correo DROP CONSTRAINT chk_envios_referencia;
ALTER TABLE envios_correo
  MODIFY tipo ENUM('activacion_admin','recuperacion','aviso_vencimiento',
    'aviso_preventivo','licencia_vencida','suspension_programada',
    'suspension_efectiva','suspension_inmediata','suspension_revocada',
    'licencia_reactivada','licencia_renovada') NOT NULL,
  ADD umbral_dias INT UNSIGNED NULL,
  ADD version_suspension INT UNSIGNED NULL,
  ADD operacion_licencia_id BIGINT UNSIGNED NULL,
  ADD INDEX idx_envios_operacion_licencia
    (negocio_id,licencia_id,operacion_licencia_id),
  ADD CONSTRAINT fk_envios_operacion_licencia
    FOREIGN KEY (negocio_id,licencia_id,operacion_licencia_id)
    REFERENCES operaciones_licencia(negocio_id,licencia_id,id);
ALTER TABLE envios_correo
  ADD CONSTRAINT chk_envios_referencia CHECK (COALESCE((
    (tipo IN ('activacion_admin','recuperacion') AND codigo_acceso_id IS NOT NULL
      AND licencia_id IS NULL AND version_vencimiento IS NULL AND umbral_dias IS NULL
      AND version_suspension IS NULL AND operacion_licencia_id IS NULL)
    OR (tipo IN ('aviso_vencimiento','licencia_vencida') AND codigo_acceso_id IS NULL
      AND licencia_id IS NOT NULL AND version_vencimiento >= 1 AND umbral_dias IS NULL
      AND version_suspension IS NULL AND operacion_licencia_id IS NULL)
    OR (tipo = 'aviso_preventivo' AND codigo_acceso_id IS NULL
      AND licencia_id IS NOT NULL AND version_vencimiento >= 1 AND umbral_dias IN (7,15)
      AND version_suspension IS NULL AND operacion_licencia_id IS NULL)
    OR (tipo IN ('suspension_programada','suspension_efectiva','suspension_inmediata')
      AND codigo_acceso_id IS NULL AND licencia_id IS NOT NULL
      AND version_vencimiento IS NULL AND umbral_dias IS NULL
      AND version_suspension >= 1 AND operacion_licencia_id IS NULL)
    OR (tipo IN ('suspension_revocada','licencia_reactivada','licencia_renovada')
      AND codigo_acceso_id IS NULL AND licencia_id IS NOT NULL
      AND version_vencimiento IS NULL AND umbral_dias IS NULL
      AND version_suspension IS NULL AND operacion_licencia_id IS NOT NULL)
  ), 0));

-- ALA-T019–T020: la separación nueva parte de cero; intervalo_minutos es legado.
ALTER TABLE configuracion_agenda
  ADD tiempo_entre_citas_minutos INT UNSIGNED NOT NULL DEFAULT 0,
  ADD CONSTRAINT chk_agenda_tiempo_entre_citas CHECK (
    tiempo_entre_citas_minutos BETWEEN 0 AND 60
    AND tiempo_entre_citas_minutos MOD 5 = 0);

-- ALA-T021–T022: fin_utc sigue siendo el fin de atención, no el protegido.
-- Las citas anteriores reciben separación cero y fin protegido idéntico.
ALTER TABLE citas
  ADD separacion_minutos INT UNSIGNED NOT NULL DEFAULT 0,
  ADD fin_ocupacion_utc DATETIME(3) NULL,
  ADD CONSTRAINT chk_citas_separacion CHECK (
    separacion_minutos BETWEEN 0 AND 60 AND separacion_minutos MOD 5 = 0),
  ADD CONSTRAINT chk_citas_fin_ocupacion CHECK (
    fin_ocupacion_utc IS NULL OR
    fin_ocupacion_utc = DATE_ADD(fin_utc, INTERVAL separacion_minutos MINUTE));
UPDATE citas SET fin_ocupacion_utc = fin_utc WHERE fin_ocupacion_utc IS NULL;

-- Los apartados previos carecen de condiciones de concesión comprobables.
-- El contexto nuevo se escribirá completo en una sola operación posterior.
ALTER TABLE bloqueos_temporales
  ADD separacion_minutos INT UNSIGNED NULL,
  ADD fin_ocupacion_utc DATETIME(3) NULL,
  ADD modo_concesion VARCHAR(20) NULL,
  ADD version_reglas INT UNSIGNED NULL,
  ADD CONSTRAINT chk_bt_contexto_protegido CHECK (COALESCE((
    (fin_ocupacion_utc IS NULL AND separacion_minutos IS NULL
      AND modo_concesion IS NULL AND version_reglas IS NULL)
    OR (fin_ocupacion_utc IS NOT NULL AND separacion_minutos IS NOT NULL
      AND modo_concesion IS NOT NULL AND version_reglas IS NOT NULL
      AND separacion_minutos BETWEEN 0 AND 60 AND separacion_minutos MOD 5 = 0
      AND modo_concesion IN ('ventana_libre','agenda_compacta')
      AND version_reglas >= 1)
  ), 0)),
  ADD CONSTRAINT chk_bt_fin_ocupacion CHECK (
    fin_ocupacion_utc IS NULL OR
    fin_ocupacion_utc = DATE_ADD(fin_utc, INTERVAL separacion_minutos MINUTE));

-- ALA-T023–T024: NULL mantiene citas anteriores y manuales sin origen inventado.
-- Un origen no nulo queda reservado por negocio y la búsqueda telefónica usa índice.
ALTER TABLE citas
  ADD apartado_origen_id INT UNSIGNED NULL,
  ADD UNIQUE KEY uq_citas_apartado_origen (negocio_id,apartado_origen_id),
  ADD INDEX idx_citas_contacto_sucursal_inicio
    (negocio_id,sucursal_id,telefono_contacto,inicio_utc),
  ADD CONSTRAINT fk_citas_apartado_origen
    FOREIGN KEY (negocio_id,apartado_origen_id)
    REFERENCES bloqueos_temporales(negocio_id,id) ON DELETE RESTRICT;

-- ALA-T025–T026: primero se identifica el intento anterior; después el apartado
-- apunta al intento actual. Las FKs compuestas impiden referencias de otro negocio.
ALTER TABLE intentos_reserva_publica
  ADD intento_anterior_id BIGINT UNSIGNED NULL,
  ADD UNIQUE KEY uq_irp_intento_anterior (negocio_id,intento_anterior_id),
  ADD CONSTRAINT fk_irp_intento_anterior
    FOREIGN KEY (negocio_id,intento_anterior_id)
    REFERENCES intentos_reserva_publica(negocio_id,id) ON DELETE RESTRICT;
ALTER TABLE bloqueos_temporales
  ADD intento_actual_id BIGINT UNSIGNED NULL,
  ADD INDEX idx_bt_intento_actual (negocio_id,intento_actual_id),
  ADD CONSTRAINT fk_bt_intento_actual
    FOREIGN KEY (negocio_id,intento_actual_id)
    REFERENCES intentos_reserva_publica(negocio_id,id) ON DELETE RESTRICT;

-- M4-T007–T008: versiones iniciales sin cambiar snapshots ni el índice telefónico.
-- M4-T013–T015: Cita/Cliente usan columnas explícitas, no incrementos automáticos
-- de ORM. IntentoCitaManual y EventoCita reflejan el DDL y sus referencias siguientes.
ALTER TABLE citas
  ADD version INT UNSIGNED NOT NULL DEFAULT 1,
  ADD CONSTRAINT chk_citas_version CHECK (version >= 1);
ALTER TABLE clientes
  ADD version INT UNSIGNED NOT NULL DEFAULT 1,
  ADD CONSTRAINT chk_clientes_version CHECK (version >= 1);

-- M4-T009: la clave pertenece al actor y negocio. Solo se persiste la huella,
-- nunca el formulario, el contacto ni las notas del envío manual.
CREATE TABLE intentos_cita_manual (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  negocio_id INT UNSIGNED NOT NULL,
  actor_usuario_id INT UNSIGNED NOT NULL,
  clave VARCHAR(64) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  contenido_hash CHAR(64) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  estado ENUM('preparado','registrado','no_registrado') NOT NULL DEFAULT 'preparado',
  cita_id INT UNSIGNED NULL,
  creado_en DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  actualizado_en DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6)
    ON UPDATE CURRENT_TIMESTAMP(6),
  resuelto_en DATETIME(6) NULL,
  PRIMARY KEY (id),
  UNIQUE KEY uq_icm_negocio_id (negocio_id,id),
  UNIQUE KEY uq_icm_actor_clave (negocio_id,actor_usuario_id,clave),
  UNIQUE KEY uq_icm_cita (negocio_id,cita_id),
  CONSTRAINT chk_icm_clave CHECK (
    CHAR_LENGTH(clave) BETWEEN 16 AND 64 AND BINARY clave = BINARY TRIM(clave)),
  CONSTRAINT chk_icm_hash CHECK (contenido_hash REGEXP '^[0-9a-f]{64}$'),
  CONSTRAINT chk_icm_resultado CHECK (
    (estado='preparado' AND cita_id IS NULL AND resuelto_en IS NULL)
    OR (estado='registrado' AND cita_id IS NOT NULL AND resuelto_en IS NOT NULL)
    OR (estado='no_registrado' AND cita_id IS NULL AND resuelto_en IS NOT NULL))
) ENGINE=InnoDB;

-- M4-T010: cada revisión agrega un evento con actor de personal o sesión pública.
-- No se inventan eventos históricos para citas previas a esta migración.
CREATE TABLE eventos_cita (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  negocio_id INT UNSIGNED NOT NULL,
  cita_id INT UNSIGNED NOT NULL,
  actor_usuario_id INT UNSIGNED NULL,
  sesion_publica_id INT UNSIGNED NULL,
  accion ENUM('alta','cambio_estado','cancelacion','reactivacion','cambio_horario') NOT NULL,
  ocurrido_en DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  version_resultante INT UNSIGNED NOT NULL,
  valores_antes JSON NULL,
  valores_despues JSON NOT NULL,
  motivo VARCHAR(2000) NULL,
  PRIMARY KEY (id),
  UNIQUE KEY uq_ec_negocio_id (negocio_id,id),
  UNIQUE KEY uq_ec_cita_version (negocio_id,cita_id,version_resultante),
  CONSTRAINT chk_ec_actor CHECK (
    (actor_usuario_id IS NOT NULL AND sesion_publica_id IS NULL)
    OR (actor_usuario_id IS NULL AND sesion_publica_id IS NOT NULL)),
  CONSTRAINT chk_ec_origen_publico CHECK (sesion_publica_id IS NULL OR accion='alta'),
  CONSTRAINT chk_ec_version CHECK (version_resultante >= 1)
) ENGINE=InnoDB;
-- Los triggers de una sola sentencia permiten ejecutar este script sin DELIMITER.
CREATE TRIGGER trg_ec_no_actualizar BEFORE UPDATE ON eventos_cita
  FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='El historial de citas es inmutable.';
CREATE TRIGGER trg_ec_no_borrar BEFORE DELETE ON eventos_cita
  FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='El historial de citas es inmutable.';

-- M4-T011: ampliar destinos con cliente sin aceptar un tipo nulo con ID presente.
ALTER TABLE eventos_auditoria
  DROP CONSTRAINT chk_auditoria_recurso,
  ADD CONSTRAINT chk_auditoria_recurso CHECK (
    (recurso_tipo IS NULL AND recurso_id IS NULL)
    OR (recurso_tipo IS NOT NULL
      AND recurso_tipo IN ('sucursal','servicio','profesional','horario','bloqueo','cliente')
      AND recurso_id IS NOT NULL AND recurso_id > 0));

-- M4-T012: FKs compuestas impiden referencias cruzadas. Los índices acotan
-- intentos por actor/estado y la lectura del historial por cita y fecha.
ALTER TABLE intentos_cita_manual
  ADD INDEX idx_icm_actor_estado_fecha (negocio_id,actor_usuario_id,estado,creado_en,id),
  ADD CONSTRAINT fk_icm_negocio FOREIGN KEY (negocio_id)
    REFERENCES negocios(id) ON DELETE RESTRICT,
  ADD CONSTRAINT fk_icm_actor FOREIGN KEY (negocio_id,actor_usuario_id)
    REFERENCES usuarios(negocio_id,id) ON DELETE RESTRICT,
  ADD CONSTRAINT fk_icm_cita FOREIGN KEY (negocio_id,cita_id)
    REFERENCES citas(negocio_id,id) ON DELETE RESTRICT;
ALTER TABLE eventos_cita
  ADD INDEX idx_ec_cita_fecha (negocio_id,cita_id,ocurrido_en,id),
  ADD INDEX idx_ec_actor_fecha (negocio_id,actor_usuario_id,ocurrido_en),
  ADD INDEX idx_ec_sesion (negocio_id,sesion_publica_id),
  ADD CONSTRAINT fk_ec_negocio FOREIGN KEY (negocio_id)
    REFERENCES negocios(id) ON DELETE RESTRICT,
  ADD CONSTRAINT fk_ec_cita FOREIGN KEY (negocio_id,cita_id)
    REFERENCES citas(negocio_id,id) ON DELETE RESTRICT,
  ADD CONSTRAINT fk_ec_actor FOREIGN KEY (negocio_id,actor_usuario_id)
    REFERENCES usuarios(negocio_id,id) ON DELETE RESTRICT,
  ADD CONSTRAINT fk_ec_sesion FOREIGN KEY (negocio_id,sesion_publica_id)
    REFERENCES sesiones_reserva_publica(negocio_id,id) ON DELETE RESTRICT;

-- M5-T009–T010: identidad UTF-8 binaria y referencia de fusión por negocio.
-- La unicidad de identidad se añade al final, después de conciliar duplicados heredados.
ALTER TABLE clientes
  ADD nombre_normalizado VARBINARY(1800) NULL,
  ADD fusionado_en_id INT UNSIGNED NULL,
  ADD INDEX idx_clientes_fusion (negocio_id,fusionado_en_id),
  ADD CONSTRAINT fk_clientes_fusion FOREIGN KEY (negocio_id,fusionado_en_id)
    REFERENCES clientes(negocio_id,id) ON DELETE RESTRICT;

-- M5-T011: operación por actor y clave exacta. Guarda referencias y versiones.
CREATE TABLE uniones_cliente (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  negocio_id INT UNSIGNED NOT NULL,
  origen_id INT UNSIGNED NOT NULL,
  destino_id INT UNSIGNED NOT NULL,
  actor_usuario_id INT UNSIGNED NOT NULL,
  version_origen INT UNSIGNED NOT NULL,
  version_destino INT UNSIGNED NOT NULL,
  clave VARCHAR(64) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  ocurrido_en DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  PRIMARY KEY (id),
  UNIQUE KEY uq_uc_negocio_id (negocio_id,id),
  UNIQUE KEY uq_uc_actor_clave (negocio_id,actor_usuario_id,clave),
  INDEX idx_uc_origen (negocio_id,origen_id),
  INDEX idx_uc_destino (negocio_id,destino_id),
  CONSTRAINT chk_uc_fichas CHECK (origen_id <> destino_id),
  CONSTRAINT chk_uc_versiones CHECK (version_origen >= 1 AND version_destino >= 1),
  CONSTRAINT chk_uc_clave CHECK (CHAR_LENGTH(clave) BETWEEN 16 AND 64 AND BINARY clave = BINARY TRIM(clave)),
  CONSTRAINT fk_uc_negocio FOREIGN KEY (negocio_id)
    REFERENCES negocios(id) ON DELETE RESTRICT,
  CONSTRAINT fk_uc_origen FOREIGN KEY (negocio_id,origen_id)
    REFERENCES clientes(negocio_id,id) ON DELETE RESTRICT,
  CONSTRAINT fk_uc_destino FOREIGN KEY (negocio_id,destino_id)
    REFERENCES clientes(negocio_id,id) ON DELETE RESTRICT,
  CONSTRAINT fk_uc_actor FOREIGN KEY (negocio_id,actor_usuario_id)
    REFERENCES usuarios(negocio_id,id) ON DELETE RESTRICT
) ENGINE=InnoDB;

-- M5-T021: huella de la aceptación. Los datos propuestos no se conservan en la operación.
ALTER TABLE uniones_cliente
  ADD contenido_hash CHAR(64) CHARACTER SET ascii COLLATE ascii_bin NULL,
  ADD CONSTRAINT chk_uc_contenido_hash CHECK (contenido_hash IS NULL OR contenido_hash REGEXP '^[0-9a-f]{64}$');

-- M5-T027: solo la ficha activa participa en la identidad única del negocio.
-- La instalación de actualización comprueba antes las claves faltantes y duplicadas.
ALTER TABLE clientes
  ADD nombre_activo VARBINARY(1800)
    GENERATED ALWAYS AS (IF(fusionado_en_id IS NULL, nombre_normalizado, NULL)) PERSISTENT,
  ADD CONSTRAINT chk_clientes_clave_activa CHECK (fusionado_en_id IS NOT NULL OR nombre_normalizado IS NOT NULL),
  ADD UNIQUE KEY uq_clientes_identidad_activa (negocio_id,nombre_activo,telefono);

-- M5-T044: recursos raster separados por negocio. La caducidad aplica mientras
-- el recurso no está referenciado por la configuración publicada.
CREATE TABLE recursos_portal (
  negocio_id INT UNSIGNED NOT NULL,
  id CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  contenido MEDIUMBLOB NOT NULL,
  mime VARCHAR(10) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  ancho SMALLINT UNSIGNED NOT NULL,
  alto SMALLINT UNSIGNED NOT NULL,
  creado_en DATETIME(6) NOT NULL,
  expira_en DATETIME(6) NOT NULL,
  PRIMARY KEY (negocio_id,id),
  INDEX idx_recursos_portal_expiracion (negocio_id,expira_en),
  CONSTRAINT chk_recursos_portal_mime CHECK (mime IN ('image/png', 'image/jpeg', 'image/webp')),
  CONSTRAINT chk_recursos_portal_dimensiones CHECK (ancho BETWEEN 1 AND 2048 AND alto BETWEEN 1 AND 2048),
  CONSTRAINT chk_recursos_portal_tamano CHECK (OCTET_LENGTH(contenido) BETWEEN 1 AND 2097152),
  CONSTRAINT chk_recursos_portal_expiracion CHECK (expira_en > creado_en),
  CONSTRAINT fk_recursos_portal_negocio FOREIGN KEY (negocio_id)
    REFERENCES negocios(id) ON DELETE RESTRICT
) ENGINE=InnoDB;

-- La referencia compuesta identifica el logo publicado del propio negocio.
CREATE TABLE personalizacion_portal (
  negocio_id INT UNSIGNED NOT NULL,
  version INT UNSIGNED NOT NULL,
  fondo CHAR(7) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  texto CHAR(7) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  acento CHAR(7) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  logo_id CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NULL,
  creado_en DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  actualizado_en DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6) ON UPDATE CURRENT_TIMESTAMP(6),
  PRIMARY KEY (negocio_id),
  INDEX idx_personalizacion_portal_logo (negocio_id,logo_id),
  CONSTRAINT chk_personalizacion_portal_version CHECK (version >= 1),
  CONSTRAINT chk_personalizacion_portal_colores CHECK (
    fondo REGEXP '^#[0-9A-Fa-f]{6}$' AND texto REGEXP '^#[0-9A-Fa-f]{6}$' AND acento REGEXP '^#[0-9A-Fa-f]{6}$'),
  CONSTRAINT fk_personalizacion_portal_negocio FOREIGN KEY (negocio_id)
    REFERENCES negocios(id) ON DELETE RESTRICT,
  CONSTRAINT fk_personalizacion_portal_logo FOREIGN KEY (negocio_id,logo_id)
    REFERENCES recursos_portal(negocio_id,id) ON DELETE RESTRICT
-- Esta tabla termina antes de declarar los plazos de automatización.
) ENGINE=InnoDB;
-- M5-T054: plazos versionados por negocio. Los defaults solo aplican a filas nuevas.
CREATE TABLE configuracion_automatizaciones (
  negocio_id INT UNSIGNED NOT NULL,
  version INT UNSIGNED NOT NULL DEFAULT 1,
  plazo_confirmacion_horas TINYINT UNSIGNED NOT NULL DEFAULT 12,
  recordatorio_horas TINYINT UNSIGNED NOT NULL DEFAULT 24,
  PRIMARY KEY (negocio_id),
  CONSTRAINT fk_ca_negocio FOREIGN KEY (negocio_id) REFERENCES negocios(id) ON DELETE RESTRICT,
  CONSTRAINT chk_ca_version CHECK (version >= 1),
  CONSTRAINT chk_ca_plazo CHECK (plazo_confirmacion_horas BETWEEN 6 AND 24),
  CONSTRAINT chk_ca_recordatorio CHECK (recordatorio_horas BETWEEN 12 AND 48)
) ENGINE=InnoDB;

-- M5-T055/T072: el DDL inicia vacío; la migración T072 clasifica citas ya existentes
-- como manual_heredada sin plazos ni trabajos retroactivos.
CREATE TABLE condiciones_confirmacion_cita (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  negocio_id INT UNSIGNED NOT NULL,
  cita_id INT UNSIGNED NOT NULL,
  generacion INT UNSIGNED NOT NULL,
  categoria ENUM('normal','proxima','manual_heredada') NOT NULL,
  instante_base DATETIME(3) NOT NULL,
  plazo_aplicado_minutos SMALLINT UNSIGNED NULL,
  vencimiento_utc DATETIME(3) NULL,
  motivo_seguimiento VARCHAR(500) NULL,
  contacto_autorizado TINYINT NOT NULL DEFAULT 0,
  estado_politica ENUM('pendiente','confirmada','seguimiento_manual','cancelada','anulada') NOT NULL DEFAULT 'pendiente',
  version_configuracion INT UNSIGNED NULL,
  confirmado_en DATETIME(3) NULL,
  origen_confirmacion ENUM('personal','whatsapp') NULL,
  PRIMARY KEY (id),
  UNIQUE KEY uq_ccc_negocio_cita_generacion (negocio_id,cita_id,generacion),
  UNIQUE KEY uq_ccc_referencia_vigente (negocio_id,cita_id,generacion,id),
  INDEX idx_ccc_vencimiento (estado_politica,vencimiento_utc),
  CONSTRAINT fk_ccc_cita FOREIGN KEY (negocio_id,cita_id) REFERENCES citas(negocio_id,id) ON DELETE RESTRICT,
  CONSTRAINT chk_ccc_generacion CHECK (generacion >= 1),
  CONSTRAINT chk_ccc_plazo CHECK (plazo_aplicado_minutos IS NULL OR plazo_aplicado_minutos > 0),
  CONSTRAINT chk_ccc_vencimiento CHECK (vencimiento_utc IS NULL OR plazo_aplicado_minutos IS NOT NULL),
  CONSTRAINT chk_ccc_contacto_autorizado CHECK (contacto_autorizado IN (0,1)),
  CONSTRAINT chk_ccc_confirmacion CHECK ((confirmado_en IS NULL AND origen_confirmacion IS NULL)
    OR (confirmado_en IS NOT NULL AND origen_confirmacion IS NOT NULL))
) ENGINE=InnoDB;

-- M5-T056: la FK compuesta impide apuntar a otra cita, generación o negocio.
ALTER TABLE citas
  ADD generacion_automatizacion INT UNSIGNED NULL,
  ADD condicion_vigente_id BIGINT UNSIGNED NULL,
  ADD causa_cancelacion ENUM('falta_confirmacion_plazo') NULL,
  ADD INDEX idx_citas_condicion_vigente (negocio_id,id,generacion_automatizacion,condicion_vigente_id),
  ADD CONSTRAINT chk_citas_condicion_vigente CHECK (
    (generacion_automatizacion IS NULL AND condicion_vigente_id IS NULL)
    OR (generacion_automatizacion >= 1 AND condicion_vigente_id IS NOT NULL)),
  ADD CONSTRAINT chk_citas_causa_cancelacion CHECK (causa_cancelacion IS NULL OR estado='cancelada'),
  ADD CONSTRAINT fk_citas_condicion_vigente FOREIGN KEY
    (negocio_id,id,generacion_automatizacion,condicion_vigente_id)
    REFERENCES condiciones_confirmacion_cita(negocio_id,cita_id,generacion,id) ON DELETE RESTRICT;

-- M5-T057: el actor derivado clasifica historia sin actualizar eventos inmutables.
ALTER TABLE eventos_cita
  DROP CONSTRAINT chk_ec_actor,
  ADD referencia_whatsapp VARCHAR(128) NULL,
  ADD proceso_sistema VARCHAR(80) NULL,
  ADD actor_tipo VARCHAR(20) AS (CASE
    WHEN actor_usuario_id IS NOT NULL THEN 'usuario'
    WHEN sesion_publica_id IS NOT NULL THEN 'sesion_publica'
    WHEN referencia_whatsapp IS NOT NULL THEN 'cliente_whatsapp'
    WHEN proceso_sistema IS NOT NULL THEN 'sistema'
    ELSE NULL END) PERSISTENT,
  ADD INDEX idx_ec_referencia_whatsapp (negocio_id,referencia_whatsapp),
  ADD CONSTRAINT chk_ec_actor CHECK (
    (actor_usuario_id IS NOT NULL) + (sesion_publica_id IS NOT NULL)
    + (referencia_whatsapp IS NOT NULL) + (proceso_sistema IS NOT NULL) = 1),
  ADD CONSTRAINT chk_ec_referencia_whatsapp CHECK (
    referencia_whatsapp IS NULL OR CHAR_LENGTH(TRIM(referencia_whatsapp)) > 0),
  ADD CONSTRAINT chk_ec_proceso_sistema CHECK (
    proceso_sistema IS NULL OR CHAR_LENGTH(TRIM(proceso_sistema)) > 0),
  ADD CONSTRAINT chk_ec_accion_whatsapp CHECK (referencia_whatsapp IS NULL OR accion='cambio_estado'),
  ADD CONSTRAINT chk_ec_accion_sistema CHECK (proceso_sistema IS NULL OR accion='cancelacion');

-- M5-T059: un remitente por negocio y solo una referencia a secreto externo.
CREATE TABLE canales_whatsapp (
  negocio_id INT UNSIGNED NOT NULL,
  remitente_externo_id VARCHAR(100) NOT NULL,
  secreto_ref VARCHAR(200) NOT NULL,
  version INT UNSIGNED NOT NULL DEFAULT 1,
  habilitado TINYINT(1) NOT NULL DEFAULT 0,
  creado_en DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  actualizado_en DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6) ON UPDATE CURRENT_TIMESTAMP(6),
  PRIMARY KEY (negocio_id),
  UNIQUE KEY uq_cw_remitente (remitente_externo_id),
  CONSTRAINT fk_cw_negocio FOREIGN KEY (negocio_id) REFERENCES negocios(id) ON DELETE RESTRICT,
  CONSTRAINT chk_cw_remitente CHECK (CHAR_LENGTH(TRIM(remitente_externo_id)) > 0),
  CONSTRAINT chk_cw_secreto_ref CHECK (secreto_ref REGEXP '^secret://[A-Za-z0-9/_-]+$'),
  CONSTRAINT chk_cw_version CHECK (version >= 1),
  CONSTRAINT chk_cw_habilitado CHECK (habilitado IN (0,1))
) ENGINE=InnoDB;

-- M5-T060: efecto durable con generación, programación, reintentos y lease.
CREATE TABLE envios_whatsapp (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  negocio_id INT UNSIGNED NOT NULL,
  cita_id INT UNSIGNED NOT NULL,
  generacion INT UNSIGNED NOT NULL,
  tipo ENUM('inicial_pendiente','inicial_confirmada','recordatorio','cancelacion_por_plazo') NOT NULL,
  clave_efecto VARCHAR(160) NOT NULL,
  destino_e164 VARCHAR(16) NOT NULL,
  parametros_plantilla JSON NOT NULL,
  programado_en DATETIME(3) NOT NULL,
  util_hasta DATETIME(3) NOT NULL,
  estado ENUM('pendiente','en_proceso','aceptado','entregado','leido','fallido','incierto','descartado') NOT NULL DEFAULT 'pendiente',
  intentos INT UNSIGNED NOT NULL DEFAULT 0,
  proximo_intento_en DATETIME(3) NOT NULL,
  arrendamiento_id CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NULL,
  arrendado_hasta DATETIME(3) NULL,
  inicio_transporte_en DATETIME(3) NULL,
  correlacion_proveedor CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NULL,
  referencia_externa VARCHAR(128) NULL,
  aceptado_en DATETIME(3) NULL,
  entregado_en DATETIME(3) NULL,
  leido_en DATETIME(3) NULL,
  ultimo_error VARCHAR(255) NULL,
  creado_en DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  actualizado_en DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6) ON UPDATE CURRENT_TIMESTAMP(6),
  PRIMARY KEY (id),
  UNIQUE KEY uq_ew_negocio_id (negocio_id,id),
  UNIQUE KEY uq_ew_accion_referencia (negocio_id,cita_id,generacion,tipo,id),
  UNIQUE KEY uq_ew_clave_efecto (negocio_id,clave_efecto),
  UNIQUE KEY uq_ew_generacion_tipo (negocio_id,cita_id,generacion,tipo),
  UNIQUE KEY uq_ew_referencia_externa (negocio_id,referencia_externa),
  UNIQUE KEY uq_ew_correlacion (negocio_id,correlacion_proveedor),
  INDEX idx_ew_trabajo (estado,proximo_intento_en,arrendado_hasta),
  INDEX idx_ew_cita (negocio_id,cita_id,generacion),
  CONSTRAINT fk_ew_canal FOREIGN KEY (negocio_id) REFERENCES canales_whatsapp(negocio_id) ON DELETE RESTRICT,
  CONSTRAINT fk_ew_condicion FOREIGN KEY (negocio_id,cita_id,generacion)
    REFERENCES condiciones_confirmacion_cita(negocio_id,cita_id,generacion) ON DELETE RESTRICT,
  CONSTRAINT chk_ew_clave CHECK (BINARY clave_efecto = BINARY TRIM(clave_efecto) AND CHAR_LENGTH(clave_efecto) > 0),
  CONSTRAINT chk_ew_destino CHECK (destino_e164 REGEXP '^[+][1-9][0-9]{6,14}$'),
  CONSTRAINT chk_ew_utilidad CHECK (util_hasta > programado_en),
  CONSTRAINT chk_ew_inicio_transporte CHECK (inicio_transporte_en IS NULL OR (estado='en_proceso' AND intentos > 0)),
  CONSTRAINT chk_ew_arrendamiento CHECK (
    (estado='en_proceso' AND arrendamiento_id IS NOT NULL AND arrendado_hasta IS NOT NULL)
    OR (estado<>'en_proceso' AND arrendamiento_id IS NULL AND arrendado_hasta IS NULL))
) ENGINE=InnoDB;

-- M5-T061: el webhook conserva recibos mínimos y rechaza duplicados de la misma huella.
CREATE TABLE eventos_whatsapp (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  negocio_id INT UNSIGNED NOT NULL,
  huella_evento CHAR(64) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  evento_externo_id VARCHAR(128) NULL,
  mensaje_externo_id VARCHAR(128) NULL,
  correlacion_proveedor CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NULL,
  tipo ENUM('enviado','entregado','leido','respuesta','fallo') NOT NULL,
  recibido_en DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  proveedor_en DATETIME(6) NULL,
  remitente_hash CHAR(64) CHARACTER SET ascii COLLATE ascii_bin NULL,
  accion_hash CHAR(64) CHARACTER SET ascii COLLATE ascii_bin NULL,
  estado_procesamiento ENUM('pendiente','en_proceso','procesado','fallido') NOT NULL DEFAULT 'pendiente',
  procesado_en DATETIME(6) NULL,
  ultimo_error VARCHAR(255) NULL,
  PRIMARY KEY (id),
  UNIQUE KEY uq_evw_huella (negocio_id,huella_evento),
  INDEX idx_evw_trabajo (estado_procesamiento,recibido_en),
  INDEX idx_evw_mensaje (negocio_id,mensaje_externo_id),
  CONSTRAINT fk_evw_canal FOREIGN KEY (negocio_id) REFERENCES canales_whatsapp(negocio_id) ON DELETE RESTRICT,
  CONSTRAINT chk_evw_huella CHECK (huella_evento REGEXP '^[0-9a-f]{64}$'),
  CONSTRAINT chk_evw_remitente CHECK (remitente_hash IS NULL OR remitente_hash REGEXP '^[0-9a-f]{64}$'),
  CONSTRAINT chk_evw_accion CHECK (accion_hash IS NULL OR accion_hash REGEXP '^[0-9a-f]{64}$'),
  CONSTRAINT chk_evw_procesado CHECK (estado_procesamiento='procesado' AND procesado_en IS NOT NULL
    OR estado_procesamiento<>'procesado' AND procesado_en IS NULL)
) ENGINE=InnoDB;

-- M5-T062: solo el hash de la acción; la FK impide cruzar cita, negocio o generación.
CREATE TABLE acciones_confirmacion (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  negocio_id INT UNSIGNED NOT NULL,
  cita_id INT UNSIGNED NOT NULL,
  generacion INT UNSIGNED NOT NULL,
  tipo_envio ENUM('inicial_pendiente','inicial_confirmada','recordatorio','cancelacion_por_plazo') NOT NULL DEFAULT 'inicial_pendiente',
  envio_id BIGINT UNSIGNED NOT NULL,
  token_hash CHAR(64) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  expira_en DATETIME(3) NOT NULL,
  consumido_en DATETIME(3) NULL,
  creado_en DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  PRIMARY KEY (id),
  UNIQUE KEY uq_ac_hash (token_hash),
  UNIQUE KEY uq_ac_envio (negocio_id,envio_id),
  INDEX idx_ac_generacion (negocio_id,cita_id,generacion),
  CONSTRAINT fk_ac_envio FOREIGN KEY (negocio_id,cita_id,generacion,tipo_envio,envio_id)
    REFERENCES envios_whatsapp(negocio_id,cita_id,generacion,tipo,id) ON DELETE RESTRICT,
  CONSTRAINT chk_ac_tipo CHECK (tipo_envio='inicial_pendiente'),
  CONSTRAINT chk_ac_hash CHECK (token_hash REGEXP '^[0-9a-f]{64}$'),
  CONSTRAINT chk_ac_vencimiento CHECK (expira_en > creado_en),
  CONSTRAINT chk_ac_consumo CHECK (consumido_en IS NULL OR consumido_en >= creado_en)
) ENGINE=InnoDB;

-- M5-T103: cabecera del actor y filas históricas sin referencias a catálogos vivos.
CREATE TABLE cortes_reporte (
  id CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  negocio_id INT UNSIGNED NOT NULL,
  actor_usuario_id INT UNSIGNED NOT NULL,
  filtros JSON NOT NULL,
  fecha_corte DATETIME(3) NOT NULL,
  expira_en DATETIME(3) NOT NULL,
  completo BOOLEAN NOT NULL DEFAULT FALSE,
  PRIMARY KEY (id),
  INDEX idx_cr_actor (negocio_id,actor_usuario_id),
  INDEX idx_cr_expira (expira_en),
  CONSTRAINT fk_cr_actor FOREIGN KEY (negocio_id,actor_usuario_id)
    REFERENCES usuarios(negocio_id,id) ON DELETE RESTRICT,
  CONSTRAINT chk_cr_expira CHECK (expira_en = DATE_ADD(fecha_corte, INTERVAL 1 DAY)),
  CONSTRAINT chk_cr_completo CHECK (completo IN (0,1))
) ENGINE=InnoDB;

CREATE TABLE filas_corte_reporte (
  corte_id CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  cita_id INT UNSIGNED NOT NULL,
  sucursal_id INT UNSIGNED NOT NULL,
  personal_id INT UNSIGNED NOT NULL,
  servicio_id INT UNSIGNED NOT NULL,
  nombre_sucursal VARCHAR(150) NULL,
  nombre_profesional VARCHAR(150) NULL,
  nombre_servicio VARCHAR(150) NULL,
  fecha_civil DATE NOT NULL,
  inicio_utc DATETIME(3) NOT NULL,
  fin_utc DATETIME(3) NOT NULL,
  estado ENUM('pendiente','confirmada','completada','cancelada','no_asistio') NOT NULL,
  origen ENUM('portal_publico','manual') NOT NULL,
  costo_aceptado DECIMAL(10,2) NULL,
  causa_cancelacion ENUM('falta_confirmacion_plazo') NULL,
  PRIMARY KEY (corte_id,cita_id),
  INDEX idx_fcr_orden (corte_id,fecha_civil,inicio_utc,cita_id),
  CONSTRAINT fk_fcr_corte FOREIGN KEY (corte_id) REFERENCES cortes_reporte(id) ON DELETE CASCADE
) ENGINE=InnoDB;

-- Se puede eliminar el corte completo por caducidad mediante el borrado en cascada.
CREATE TRIGGER trg_fcr_no_actualizar BEFORE UPDATE ON filas_corte_reporte
FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='La fila del corte es inmutable';

CREATE TRIGGER trg_fcr_no_borrar BEFORE DELETE ON filas_corte_reporte
FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='La fila del corte es inmutable';

CREATE TRIGGER trg_fcr_corte_abierto BEFORE INSERT ON filas_corte_reporte
FOR EACH ROW SET NEW.corte_id = (
  SELECT id FROM cortes_reporte WHERE id=NEW.corte_id AND completo=0 FOR UPDATE
);
