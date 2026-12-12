# POS Hamburguesería · Guía completa

Un solo proyecto que genera **dos apps** conectadas a la misma base de datos en línea (Supabase):

| App | Se instala en | La usa | Qué hace |
|---|---|---|---|
| **Caja** | PC con Windows de cada local | Cajera | Vender, cobrar, imprimir ticket (con logo) por Bluetooth. Nada más. |
| **Admin** | Tu celular Android | Tú | Resumen (ganancia − gastos por día y mes, por sucursal o todas), inventario, precios, recetas de insumos, gastos, sucursales y cajeros. |

Cada app rechaza a quien no corresponde. La seguridad está en la base de datos, no solo en la pantalla.

> **Estado honesto:** el código está completo pero **todavía no se ha compilado ni probado con una impresora
> real**. En el primer arranque puede aparecer algún error pequeño. Prueba con calma antes de usarlo en el local.
> Los instaladores (.exe y .apk) **no vienen dentro de este zip**: se generan solos en GitHub (Paso 4),
> sin que tengas que instalar programación en tu PC.

---

## PASO 1 · Conectar la base de datos (Supabase)

1. Entra a https://supabase.com → crea una cuenta → **New project**. Ponle nombre, una contraseña
   fuerte (guárdala) y la región más cercana. Espera 1-2 minutos a que termine de crearse.
2. En el menú izquierdo abre **SQL Editor** → **New query**.
3. Abre el archivo `supabase/schema.sql`, copia **todo** su contenido, pégalo y pulsa **Run**.
   Debe decir "Success". (Crea las tablas, la seguridad, una sucursal llamada "Principal", las recetas
   y el control de versiones.)
   - *Si te sale un error como* `type "stock" does not exist` *es porque ese proyecto ya tiene tablas de una
     versión vieja.* Si no tienes datos reales, ejecuta primero `supabase/00_limpiar.sql` (borra todo lo del
     POS) y luego `schema.sql` completo. Después recrea tus perfiles con las 2 líneas finales de `00_limpiar.sql`.
   - `update_v2.sql` solo sirve si ya tienes la versión con sucursales (con tablas `branches` y `stock`).
4. Ve a **Project Settings → API** y copia dos datos:
   - **Project URL** (algo como `https://abcd1234.supabase.co`)
   - **anon public key** (una clave larga). Esta NO es la `service_role`: nunca uses esa.
5. Abre `lib/common.dart` y reemplaza:

       const supabaseUrl = 'https://TU-PROYECTO.supabase.co';   ->  tu Project URL
       const supabaseKey = 'TU-ANON-KEY';                       ->  tu anon public key

6. Abre `lib/ticket.dart` y cambia `shopName` por el nombre de tu negocio.
7. Reemplaza `assets/logo.png` por tu logo (ver consejos en el Paso 7).

Nota: el plan gratis de Supabase puede pausar proyectos que casi no se usan; revisa las condiciones
vigentes en su página de precios.

## PASO 2 · Crear usuarios (tú y cada cajero)

Supabase pide un correo, pero la app solo pide **usuario y contraseña**. Para el usuario `jose`:

1. **Authentication → Users → Add user → Create new user**.
2. Email: `jose@pos.app` (siempre termina en `@pos.app`; es interno, no se envía nada).
3. Password: la que quieras. Marca **Auto Confirm User**. Create.
4. En la app escribirán solo `jose` y la contraseña.

**Tu usuario será administrador.** Créalo igual (ej. `admin@pos.app`) y en el SQL Editor ejecuta:

    update profiles set role = 'admin' where username = 'admin';

Los demás quedan como cajeros; después les asignas sucursal desde la app Admin.
Si alguien olvida su contraseña: Authentication → Users → ese usuario → cambiar contraseña.

## PASO 3 · Sube el proyecto a GitHub (para que se compile solo)

1. Crea una cuenta en https://github.com y luego **New repository**: nombre `pos-burger`, marca **Private**.
2. En el repositorio nuevo: **uploading an existing file** → arrastra **todo el contenido** de la carpeta
   `pos_burger` (incluida la carpeta oculta `.github`) → **Commit changes**.
3. Comprueba que existe `.github/workflows/build.yml` en el repositorio. Si no, la compilación no arranca.

## PASO 4 · Generar las apps (Windows y celular)

1. En tu repositorio, pestaña **Releases → Create a new release**.
2. En "Choose a tag" escribe `v1.0.0` → **Create new tag** → **Publish release**.
3. Pestaña **Actions**: verás "Compilar apps" corriendo (10-20 minutos). Espera el check verde.
4. Vuelve a **Releases → v1.0.0**: aparecerán dos archivos:
   - `pos-caja-windows.zip` → la app de Windows.
   - `pos-admin.apk` → la app del celular.
5. Si algo falla (cruz roja), entra a esa ejecución en Actions, copia el mensaje de error y pásamelo.

(Alternativa: pestaña Actions → "Compilar apps" → **Run workflow**: genera los archivos como descargas
de esa ejecución, sin crear un release.)

## PASO 5 · PC de la caja (Windows)

1. Descarga `pos-caja-windows.zip` y descomprímelo en `C:\POS\` (que quede `C:\POS\pos_burger.exe`).
   Si Windows muestra "Windows protegió tu PC": **Más información → Ejecutar de todas formas**
   (pasa porque la app no está firmada).
2. Crea un acceso directo de `pos_burger.exe` en el escritorio.
3. **Emparejar la impresora Bluetooth:** enciende la impresora → Configuración de Windows → Bluetooth y
   dispositivos → Agregar dispositivo → Bluetooth → elige la impresora (clave habitual `0000` o `1234`).
4. **Encontrar su puerto COM:** Configuración → Bluetooth y dispositivos → Dispositivos → *Más opciones de
   dispositivos y Bluetooth* → pestaña **Puertos COM**. Anota el puerto "Saliente" de tu impresora (ej. `COM5`).
5. Abre la app, entra con el usuario del cajero y pulsa el ícono de impresora ⚙ (arriba a la derecha):
   elige el puerto COM, el papel (58 u 80 mm) y **Imprimir prueba**. Solo se configura una vez por PC.
6. Si no sale nada: revisa que la impresora esté encendida y emparejada, prueba el otro puerto COM de la
   lista, y que el papel elegido sea el correcto. Si el ticket de una venta falla pero la venta se guardó,
   el botón ↺ **Reimprimir** (junto a Cobrar) lo vuelve a imprimir.

## PASO 6 · Celular (administrador)

1. Descarga `pos-admin.apk` en el celular (o pásalo por cable/Drive).
2. Ábrelo y acepta **instalar apps de orígenes desconocidos** cuando lo pida.
3. Entra con tu usuario administrador.

## PASO 7 · Primer uso (desde el celular)

1. **Sucursales**: edita la sucursal "Principal" (nombre y teléfono; salen en el ticket) y asigna a cada
   cajero su sucursal. Un cajero sin sucursal no puede vender.
2. **Inventario**: arriba elige la sucursal. Toca **+** y crea:
   - **Insumos** (categoría *Insumo*): pan, carne, queso, vasos… con su stock en esa sucursal.
   - **Comidas** y **Bebidas** (precio igual en todas las sucursales; el stock es de cada una).
3. **Recetas (descuento de insumos)**: toca una hamburguesa → botón **Receta** → pon cuánto gasta cada
   venta (ej. Pan 1, Carne 1, Queso 1). Al vender, la base descuenta el producto *y* sus insumos.
   - Si el producto no se cuenta por unidades (solo depende de insumos), apaga **Controlar stock propio**.
   - Las cantidades son números enteros.
   - Si falta un insumo, la venta se bloquea: "Ya no quedan disponibles: Hamburguesa (falta Carne)".
4. **Gastos**: elige sucursal y registra gastos. En **Resumen** ves ventas − gastos por día y el acumulado
   mensual (jala hacia abajo para actualizar).
5. **Logo del ticket**: PNG simple, **fondo blanco y tinta negra**, de al menos 300 px de ancho (sin
   degradados ni sombras; la impresora es de un solo color). Reemplaza `assets/logo.png` en GitHub,
   haz el cambio y publica una versión nueva (Paso 9).

## PASO 8 · Dejar la PC de la caja solo para la app

**Nivel 1 (recomendado, sin riesgo):**
1. Windows → Cuentas → Otros usuarios → crea una cuenta **estándar** (sin administrador), p. ej. `cajera`.
2. Entra con esa cuenta, presiona `Win + R`, escribe `shell:startup`, y copia ahí el acceso directo de
   `pos_burger.exe`. La app abre sola al iniciar sesión y en **pantalla completa**.
3. Tú mantienes tu cuenta de administrador para instalar y cambiar cosas.

**Nivel 2 (bloqueo total, avanzado):** hace que Windows use la app como su única pantalla para esa cuenta
(sin escritorio ni menú Inicio). Pruébalo primero en una cuenta de prueba.
1. Con la sesión de `cajera` abierta, abre `cmd` y ejecuta (ajusta la ruta):

       reg add "HKCU\Software\Microsoft\Windows NT\CurrentVersion\Winlogon" /v Shell /t REG_SZ /d "C:\POS\pos_burger.exe" /f

2. Cierra sesión y vuelve a entrar con `cajera`: solo aparecerá la app. Para salir de la sesión usa
   `Ctrl + Alt + Supr → Cerrar sesión`.
3. **Para deshacerlo**, entra con tu cuenta de administrador y en `cmd` (como administrador):

       reg load HKU\cajera C:\Users\cajera\NTUSER.DAT
       reg delete "HKU\cajera\Software\Microsoft\Windows NT\CurrentVersion\Winlogon" /v Shell /f
       reg unload HKU\cajera

   Si la app se cierra o falla, esa cuenta queda en pantalla vacía: por eso se prueba antes.

## PASO 9 · Actualizar versiones

1. Cambia el número de versión en **dos** lugares: `version:` de `pubspec.yaml` (ej. `1.0.1+2`) y
   `appVersion` en `lib/updater.dart` (ej. `'1.0.1'`). Sube los cambios a GitHub.
2. Publica un release nuevo con la etiqueta `v1.0.1` (Paso 4). Espera los archivos nuevos.
3. En el SQL Editor de Supabase avisa a las apps (cambia usuario y repositorio):

       update app_version set version = '1.0.1',
         url = 'https://github.com/TU-USUARIO/pos-burger/releases/latest' where app = 'caja';
       update app_version set version = '1.0.1',
         url = 'https://github.com/TU-USUARIO/pos-burger/releases/latest' where app = 'admin';

4. Al abrir la app aparece "Hay una versión nueva" → **Descargar**. En Windows: cierra la app y descomprime el
   zip nuevo sobre `C:\POS\`. En el celular: abre el .apk y actualiza. Tus datos están en la nube y no se pierden.
   (Si el repositorio es privado, quien descargue debe iniciar sesión en GitHub.)

## Agregar una sucursal

1. App Admin → Sucursales → **+** (nombre y teléfono).
2. Crea el usuario del cajero (Paso 2) y asígnalo a esa sucursal.
3. Inventario → elige la sucursal nueva y carga su stock.
4. Instala la app de Caja en la PC de ese local (Paso 5) y configura su impresora.

## Si compilas en tu propia PC (opcional)

Instala Flutter 3.50 o más nuevo (docs.flutter.dev), Visual Studio 2022 con "Desktop development with C++" y Android Studio. Luego:

    flutter create --platforms=windows,android .
    flutter pub get
    flutter build windows -t lib/main_caja.dart      # sale en build\windows\x64\runner\Release\
    flutter build apk -t lib/main_admin.dart         # sale en build\app\outputs\flutter-apk\

Para Android agrega antes de `<application` en `android/app/src/main/AndroidManifest.xml`:
`<uses-permission android:name="android.permission.INTERNET"/>`

## Límites conocidos

- Sin probar con impresora real: el puerto COM y el ancho de papel pueden requerir ajustes.
- Las tildes se imprimen sin acento (muchas térmicas no las soportan).
- Si la PC pierde internet, no se puede vender (todo se valida en la nube). Modo sin conexión: no incluido.
- La actualización avisa y descarga, pero la instalación del Windows es manual (descomprimir).

## Versiones usadas (actualizadas en diciembre 2026)

Flutter 3.50 / Dart 3.14 (la compilación automática usa siempre el Flutter estable más reciente).
Paquetes: supabase_flutter 2.18.3, intl 0.20.2, shared_preferences 2.5.5, flutter_libserialport 0.7.0,
esc_pos_utils_plus 2.0.4, image 4.5.4, window_manager 0.7.1 (con su API clásica), url_launcher 6.3.2.
GitHub Actions: checkout v7, upload-artifact v7, download-artifact v8, setup-java v5, action-gh-release v3.
Los números con `^` aceptan versiones más nuevas compatibles, así que la compilación puede usar otras más recientes.
Flutter 3.50 marca como "obsoletas" las librerías material/cupertino de siempre: solo da avisos al compilar,
pero la app funciona.
