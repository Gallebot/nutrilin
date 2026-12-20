# Nutrilin

Registro de comidas, alcohol y agua para iPhone, con panel web. Le tomas foto al plato o lo describes ("3 tacos de pastor y una horchata") y Gemini estima calorías y macros; tú confirmas o corriges antes de guardar. Los datos se escriben en Apple Salud y los resúmenes por día, semana, mes y año se ven en la app y en la web.

**Demo web:** https://nutrilin-demo.onrender.com (usuario `demo`, contraseña `demo1234`, datos ficticios; la IA está simulada; si estaba dormida, la primera carga tarda cerca de un minuto).

iOS: SwiftUI · Swift Charts · HealthKit · WidgetKit · ActivityKit · App Intents
Backend y web: Python · Flask · SQLite · Jinja · Chart.js · Docker

```mermaid
flowchart LR
    Salud["Apple Salud"] <--> App["App iOS"]
    App <--> Widget["Widget y Live Activity"]
    App <-->|API REST| Flask["Flask: API y web"]
    Navegador --> Flask
    Flask <--> SQLite[(SQLite)]
    Flask --> Gemini
```

## Qué tiene

- Estimación desde foto, texto o ambos. Mientras Gemini responde puedes salir de la app: el progreso y el resultado aparecen en la Isla Dinámica, y desde ahí mismo se puede guardar o contestar si pregunta algo ("¿la horchata era grande o chica?").
- Las bebidas comunes ("2 cervezas", "1 mojito") se calculan con una tabla local, sin llamar a la IA.
- Lee de Salud pasos, calorías gastadas, sueño y peso, y muestra el balance de consumidas contra gastadas.
- Widget con los totales del día, botón de +250 ml de agua y acceso directo a la cámara. Atajos y Siri para registrar sin abrir la app.
- Un asistente para preguntas como "¿qué tanto comí esta semana?". En el iPhone usa Apple Intelligence y, si falla, pasa a Gemini.

## Algunas decisiones

- El backend genera los ejemplos de JSON llamando a su propia API, y las pruebas de Swift decodifican esos mismos archivos. Si cambia el contrato, una de las dos suites falla.
- La app sincroniza con un cursor de cambios (altas, ediciones y borrados) y cada registro lleva su id, así que reintentar no duplica nada.
- La clave de Gemini vive solo en el servidor. Las fotos se reducen a 768 px antes de subirse y se borran del servidor a las 24 horas.

Más detalle en [docs/arquitectura.md](docs/arquitectura.md).

## Correr el backend

```sh
docker build -t nutrilin backend
docker run --rm -it -v nutrilin-data:/data nutrilin python manage.py set-password
docker run --rm -p 8420:8420 -v nutrilin-data:/data nutrilin
```

Para activar Gemini, pasa `GEMINI_API_KEY` como variable de entorno; sin ella funciona todo menos la estimación por IA. La versión de demo (datos ficticios e IA simulada) se describe en [docs/demo.md](docs/demo.md), y el despliegue en servidor en [docs/despliegue.md](docs/despliegue.md).

## Instalar en tu iPhone

Cada quien usa su propio servidor y sus propios datos. Necesitas una Mac con Xcode 26 o posterior, un iPhone con iOS 26 o posterior, un Apple ID (sirve una cuenta gratuita) y un servidor con el backend corriendo.

Si solo quieres ver que funciona, salta el paso 1 y en la pantalla de inicio toca **Probar demo**: entra al servidor de demostración con datos ficticios, sin contraseña ni Tailscale.

1. **Levanta tu backend con HTTPS.** La app solo acepta direcciones `https://`. La forma más sencilla es Docker más Tailscale Serve, como se explica en [docs/despliegue.md](docs/despliegue.md); instala Tailscale también en el iPhone. Fija tu contraseña con `python manage.py set-password` y, si quieres estimaciones con IA, pasa tu propia `GEMINI_API_KEY`.
2. **Abre `ios/Nutrilin.xcodeproj`.** En los targets *Nutrilin* y *NutrilinWidgets*, en *Signing & Capabilities*, elige tu Apple ID en *Team*.
3. **Cambia los identificadores por unos tuyos.** Los originales están registrados en otra cuenta. Si usas `com.tunombre.nutrilin`:
   - Bundle Identifier de *Nutrilin*: `com.tunombre.nutrilin`
   - Bundle Identifier de *NutrilinWidgets*: `com.tunombre.nutrilin.widgets` (debe empezar con el de la app)
   - App Group `group.com.tunombre.nutrilin`, que va en **tres** lugares: `ios/Config/Nutrilin.entitlements`, `ios/Config/NutrilinWidgets.entitlements` y la constante `appGroup` de `ios/Shared/Core/SharedStore.swift`. Si alguno no coincide, compila igual pero el widget no ve los datos y la sesión no se comparte.
4. Conecta el iPhone, actívale el **Modo de desarrollador** (Ajustes → Privacidad y seguridad) y dale *Run* con el esquema *Nutrilin*. La primera vez confía en tu certificado en Ajustes → General → VPN y gestión de dispositivos.
5. En la app escribe la dirección de tu servidor (por ejemplo `https://tu-servidor.tu-tailnet.ts.net:8443`) y tu contraseña, y acepta los permisos de Apple Salud.

Con una cuenta gratuita la app deja de abrir a los 7 días y hay que volver a darle *Run* desde Xcode; tus datos siguen en el servidor y en Salud. Puedes tener hasta 3 apps instaladas así.

## Pruebas

```sh
cd backend && python -m venv .venv && .venv/bin/pip install -r requirements-dev.txt && .venv/bin/pytest
cd ios && swift test     # en macOS
```

La app se abre con `ios/Nutrilin.xcodeproj` (iOS 26+). Para instalarla en un iPhone, sigue [Instalar en tu iPhone](#instalar-en-tu-iphone).

MIT
