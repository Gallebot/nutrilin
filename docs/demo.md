# Demo de Nutrilin

La demo pública comparte una cuenta con 90 días de datos ficticios e IA simulada. Entra con el usuario `demo` y la contraseña `demo1234`. Usa solo datos y fotos ficticios.

Los cambios se borran al arrancar y cada seis horas. En el plan gratuito de Render, el servicio se duerme tras 15 minutos sin uso. La primera visita después de eso puede tardar ~1 min.

## Probar en local

Ejecuta estos comandos desde la raíz del repositorio.

```sh
docker build -f deploy/demo/Dockerfile -t nutrilin:demo .
docker run --rm --name nutrilin-demo -p 127.0.0.1:7860:7860 -e NUTRILIN_COOKIE_SECURE=0 nutrilin:demo
```

Abre [Nutrilin en tu navegador](http://127.0.0.1:7860).

## Desplegar en Render

En Render, selecciona **New > Blueprint** y elige el repositorio. Confirma el despliegue con el `render.yaml` de la raíz. Cuando termine, abre [la demo pública](https://nutrilin-demo.onrender.com).
