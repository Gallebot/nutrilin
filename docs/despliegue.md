# Despliegue de Nutrilin

## Instancia autónoma

Para arrancar una instancia independiente, usa la imagen y los comandos Docker del [README principal](../README.md#correr-el-backend). En el servidor, conserva la publicación de Docker en `127.0.0.1:8420`, habilita las cookies seguras con `-e NUTRILIN_COOKIE_SECURE=1` y sirve HTTPS a través del proxy.

## Integración opcional con Organizador

Nutrilin puede usar el hash de contraseña de otra app, Organizador, ya instalada en el mismo servidor. El backend lee el valor `password_hash` de la tabla `settings` con SQLite en modo de solo lectura. Si la contraseña cambia, las sesiones de Nutrilin se invalidan. El modo autónomo usa su propio hash, creado con `manage.py set-password`.

Las variables `NUTRILIN_ORGANIZADOR_DB` y `NUTRILIN_ORGANIZADOR_DATA_DIR` apuntan a la base y a la carpeta compartida dentro del contenedor. La clave de Gemini se busca, en ese orden, en la variable `GEMINI_API_KEY`, en el archivo `gemini_api_key` de la carpeta de Organizador si está configurada y en el mismo archivo de la carpeta de datos de Nutrilin.

El archivo [docker-compose.yml](../backend/deploy/docker-compose.yml) prepara la instalación integrada. Los ejemplos usan `/home/deploy` y `my-server.example.ts.net` como marcadores de la cuenta y del host.

1. Copia la carpeta `backend/` a `/home/deploy/nutrilin/` con el `Dockerfile` y la carpeta `deploy/` dentro. Crea `/home/deploy/nutrilin-data` y asígnala al UID y GID 1000 que usa el contenedor.
2. En `/home/deploy/nutrilin/deploy`, ejecuta `cp .env.example .env`. Ajusta `NUTRILIN_DATA` y `ORGANIZADOR_DATA` a tus montajes. El Compose monta el segundo como `:ro`. Si necesitas configurar `GEMINI_API_KEY` en el archivo, aplica `chmod 600 .env`.
3. Ejecuta `docker compose up -d --build`. Consulta `docker compose ps` y `docker compose logs --tail 50 nutrilin`. Comprueba que `curl -fsS http://127.0.0.1:8420/api/v1/health` responde.
4. Para dar acceso HTTPS solo dentro de la red privada de Tailscale, ejecuta `sudo tailscale serve --bg --https=8443 http://127.0.0.1:8420` y revisa `tailscale serve status`. El puerto `8443` permite que otra aplicación use el `443`.
5. Desde un cliente de la red privada, entra en `https://my-server.example.ts.net:8443/login` con la contraseña configurada para la instancia. Comprueba que `/api/v1/entries` devuelve `401` sin token. Crea y elimina un registro ficticio de prueba.

### Gemini y retención

Puedes configurar `GEMINI_MODEL`, `GEMINI_FALLBACK_MODEL` y `GEMINI_CHAT_MODEL` en `deploy/.env` al usar Compose. La estimación con foto prueba primero el modelo principal y la estimación de texto empieza por el modelo de respaldo. Ajustes en el iPhone y Asistente en la web muestran el consumo de Gemini de hoy. `NUTRILIN_PHOTO_HOURS` define la retención de fotos.

### Respaldos y retirada

Para la instalación con Compose, `backup.sh` crea un respaldo consistente de SQLite con `manage.py backup` y conserva las 30 copias más recientes. Si cambias `NUTRILIN_DATA`, ajusta también la ruta dentro del script. Crea la carpeta de respaldos con permisos de escritura para el usuario del contenedor y para el usuario que ejecuta cron, incluida la escritura del archivo de log. En un servidor con zona horaria UTC, esta entrada corre a las 09:00. [Script de respaldo](../backend/deploy/backup.sh).

```cron
0 9 * * * /bin/sh /home/deploy/nutrilin/deploy/backup.sh >> /home/deploy/nutrilin-data/backups/backup.log 2>&1
```

Para detener el despliegue integrado, ejecuta `docker compose down` en `deploy/` y `sudo tailscale serve --https=8443 off`. El directorio de datos del host conserva SQLite y las fotos.

## Estado comprobado

Registro histórico de las verificaciones previas a la preparación del portafolio.

### 29 de septiembre de 2026

- **Backend** con 39 pruebas aprobadas en Python 3.14, Flask 3.1 y SQLite, incluida la lectura de la contraseña de Organizador con un volumen de solo lectura y la base abierta en modo WAL. El backend generó los ejemplos de contrato usados por Swift.
- **Swift** con 8 pruebas aprobadas. La app y el widget compilaron para simulador y para dispositivo físico en Release sin firma con Xcode 27 y el SDK de iOS 27.
- **Simulador iPhone 18 Pro Max** con 90 días de datos ficticios. Se revisaron el inicio de sesión, Hoy, resúmenes semanales y mensuales, permisos de Apple Salud, guardado de una bebida con copia a Salud y Ajustes.
- **Web** con Hoy y los resúmenes revisados en el navegador con los mismos datos ficticios.
- **Servidor Ubuntu** con el contenedor en estado saludable y accesible en el puerto local `8420`. Se comprobó la lectura de la contraseña compartida, una consulta real de texto a Gemini y un respaldo. La web respondió `200` con certificado válido a través de Tailscale Serve y la API respondió `401` sin token. Se configuró el respaldo diario en cron.

### 12 de octubre de 2026

- **Backend** con 40 pruebas aprobadas, incluidas las respuestas rápidas de estimación. **Swift** con 9 pruebas aprobadas.
- En el simulador iPhone 18 Pro Max con iOS 27 se usó un servidor local con un Gemini simulado con 8 segundos de latencia. Se verificaron el progreso en la app y en la isla dinámica, el resultado con la app en segundo plano, una respuesta rápida desde la isla, la Live Activity y el guardado en la pantalla bloqueada, la apertura del editor con «Otra» y el cierre de la actividad al cancelar en la app.
- Se desplegó el backend con respuestas rápidas. El contenedor quedó en estado saludable.

### Pendientes registrados

- Probar los botones ✕ y Repetir, el estado de error y la vista de Apple Watch.
- Probar la Live Activity con fotos y después de varios minutos en segundo plano en un iPhone físico.
- Probar estimaciones de foto contra Gemini real, el widget de inicio, los Atajos y Apple Intelligence en un iPhone físico. En el simulador se comprobó el respaldo a Gemini después de un error del modelo de Apple.
