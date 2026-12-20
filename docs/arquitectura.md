# Arquitectura de Nutrilin

## Vista general

```mermaid
flowchart LR
  subgraph iPhone
    Watch[Apple Watch] -->|datos| HK[(Apple Salud)]
    App[App Nutrilin<br/>SwiftUI] <-->|lee resúmenes / escribe nutrición| HK
    App --> FM[Apple Intelligence<br/>modelo en el iPhone]
    Widget[Widget] -->|App Group + llavero| App
    Atajos[Atajos / Siri] --> App
  end
  subgraph Ubuntu["Servidor Ubuntu (Tailscale)"]
    TS[Tailscale Serve<br/>HTTPS privado]
    N[Contenedor nutrilin<br/>Flask + waitress :8420]
    NDB[(nutrilin.db<br/>+ fotos 24 h)]
    TS --> N --> NDB
  end
  App -->|HTTPS + token| TS
  Navegador[Web] -->|HTTPS + sesión| TS
  N -->|foto reducida / texto / resumen| Gemini[Gemini API]
```

- **Solo el iPhone puede leer Apple Salud.** El servidor recibe resúmenes diarios que envía la app. Los datos del Apple Watch llegan a Salud del iPhone y de ahí a Nutrilin.
- **Solo el servidor habla con Gemini.** La clave nunca sale del servidor.
- **El servidor es la fuente de verdad** de los registros. Salud recibe una copia que se mantiene al día con un cursor de cambios.

## Modelo de datos (SQLite, `nutrilin.db`)

| Tabla | Contenido |
|---|---|
| `entries` | Un registro por comida, bebida alcohólica o agua. Guarda `uid` (del cliente), tipo, momento del día, título, fecha y hora local, kcal, macros, bebidas, ml de agua, desglose JSON, origen, confianza, modelo, `revision`, `change_seq` y `deleted_at` (borrado lógico). |
| `photos` | Fotos temporales: se borran del disco y de la tabla pasadas 24 h. |
| `health_days` | Resumen diario de Salud: pasos, kcal activas y en reposo, ejercicio, sueño con fases, FC en reposo y peso. |
| `ai_log` | Cada llamada a Gemini: modelo, tokens, resultado. Sirve para vigilar la cuota gratuita. |
| `chat_messages` | Conversación del asistente web. |
| `api_sessions`, `login_attempts` | Tokens del iPhone (solo su hash) y límite de 5 intentos cada 5 min por IP. |
| `settings` | Contador `change_seq` y hash de la contraseña para instalaciones autónomas. |

- **`change_seq`**: número creciente que cambia con cada alta, edición o borrado. El iPhone pide `GET /entries?since=N` y replica esos cambios en Salud. Por eso el borrado es lógico: el iPhone necesita enterarse para quitar la muestra.
- **`uid`**: lo genera el cliente. Un reintento de `POST /entries` devuelve el registro existente en lugar de duplicarlo.

## Flujos

### Registrar con foto (app)

```mermaid
sequenceDiagram
  participant U as Tú
  participant A as App
  participant S as Servidor
  participant G as Gemini
  participant H as Apple Salud
  U->>A: foto + «con crema»
  A->>A: reduce a 768 px JPEG
  A->>S: POST /estimate (multipart)
  S->>S: guarda foto (24 h)
  S->>G: foto + texto + esquema JSON
  G-->>S: alimentos con porción, kcal y macros
  S-->>A: propuesta (totales sumados en el servidor)
  U->>A: corrige y Guardar
  A->>S: POST /entries (uid, photo_id)
  A->>S: GET /entries?since=cursor
  A->>H: guarda kcal, macros (y bebidas/agua) con identificador de sincronización
```

Desde Atajos o Siri el flujo es igual, pero sin el paso de confirmación.

### Bebidas y frecuentes (sin Gemini)

- `drinks.parse("2 cervezas y un tequila")` reconoce cantidades con número o con palabra (una, dos, media, «un par de»), plurales y marcas comunes (Tecate, Corona, Modelo…).
- Si alguna bebida del texto no se reconoce, se consulta a Gemini.
- «Frecuentes» vuelve a registrar un título que ya repetiste dos o más veces, con sus kcal y macros.

### Apple Salud

| Sentido | Qué | Cómo |
|---|---|---|
| Salud → servidor | pasos, kcal activas y en reposo, ejercicio (suma diaria); FC en reposo (promedio); peso (último del día); sueño por noche (fases) | `HKStatisticsCollectionQueryDescriptor` y `HKSampleQueryDescriptor`. Primer envío: 1 año; después desde 3 días antes del último envío. |
| Nutrilin → Salud | kcal consumidas, proteína, carbohidratos, grasa, bebidas alcohólicas, agua, peso | Cada muestra lleva `HKMetadataKeySyncIdentifier = nutrilin-<uid>-<parte>` y `HKMetadataKeySyncVersion = revision`. Una edición reemplaza la muestra; un borrado la elimina. |

**Sueño:** se asigna al día en que despiertas. Si el iPhone y el Watch registraron la misma noche, se toma la fuente con más minutos de sueño para no sumar dos veces.

**Balance:** consumidas − (activas + reposo). Solo se calcula en días con comidas registradas.

### Resúmenes

`stats.summary(periodo, fecha)` agrupa por día. En el año, la serie es mensual con promedio por día registrado. La semana va de lunes a domingo. Los promedios de kcal solo cuentan días con al menos una comida, para que un día sin registrar no baje el promedio. La web (Chart.js) y la app (Swift Charts) usan la misma respuesta.

**Colores de las gráficas:** comida = azul `#2A78D6` / `#3987E5`; alcohol = naranja `#EB6834` / `#D95926`. La paleta se comprobó con un validador de daltonismo en modo claro y oscuro. Cada gráfica tiene un solo eje, y la web incluye además la vista en tabla.

### Asistente

- **App:** `LanguageModelSession` de FoundationModels con un contexto compacto (hoy con detalle; semana, mes y año como totales). Si el modelo no está disponible o falla, pasa automáticamente a Gemini y la respuesta lo indica.
- **Web:** Gemini Flash‑Lite con el mismo tipo de contexto y las últimas 6 intervenciones.
- **Instrucciones:** responder solo con los datos proporcionados, sin metas, sin regañar y sin diagnósticos.

## Seguridad y privacidad

- **Despliegue con Compose.** Publica el puerto en `127.0.0.1:8420` y aplica un sistema de archivos de solo lectura, elimina las capacidades del contenedor y habilita `no-new-privileges`. Tailscale Serve puede proporcionar acceso HTTPS privado.
- **Web** con cookie propia `nutrilin_session`, CSRF en los formularios y CSP sin scripts en línea.
- **API** con token Bearer de 30 días. El servidor guarda su hash y lo invalida si cambia la contraseña.
- **Fotos** con validación de su formato por contenido (JPEG, PNG, WebP o HEIC) y retención de 24 horas de forma predeterminada.
- **Gemini** recibe la instrucción de ignorar texto dentro de la imagen o de la descripción que intente cambiar las reglas.

La [guía de despliegue](despliegue.md#integración-opcional-con-organizador) documenta el uso de una base de Organizador en modo de solo lectura.

## Decisiones

| Decisión | Motivo |
|---|---|
| Flask + SQLite + Docker | Un solo usuario y una base local que el servicio puede respaldar mientras está en uso. |
| Servidor como fuente de verdad; Salud recibe una copia | La web también registra y edita, y Salud no se puede leer desde el servidor. |
| Borrado lógico + cursor `change_seq` | El iPhone replica en Salud los borrados hechos desde la web. |
| Confirmar en la app; guardar directo desde Atajos | Precisión en la app y rapidez en Siri o el botón de Acción. |
| Macros guardados pero ocultos | Casi no cuestan tokens extra y conservan el historial para después. |
| Flash para fotos, Flash‑Lite para texto y chat, Apple en el iPhone | Equilibrio entre precisión y la cuota gratuita. |
| Swift 5, iOS 26+, `objectVersion 77` con carpetas sincronizadas | Las carpetas sincronizadas incorporan archivos al proyecto de Xcode al agregarlos. |
