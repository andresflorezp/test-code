# Contrato ROP → AAP

El ROP hace **una llamada por cada app, en un ambiente y una instancia**. Le dice a AAP qué desplegar, dónde y bajo qué release. AAP resuelve lo demás (servidores, credenciales, secretos), despliega y avisa el resultado.

Los valores de los ejemplos son inventados.

## La llamada

```http
POST https://<gateway-de-AAP>/api/controller/v2/job_templates/<job-template>++<Organización>/launch/
Authorization: Bearer <token>
Content-Type: application/json
```

| Parte | Fijo o variable | De dónde sale |
| --- | --- | --- |
| Gateway de AAP | Varía por entorno. Hay un AAP (versión 2.6) por entorno: uno para dev, otro para sit, y así | Self Service: mapa `environment` → AAP |
| Job Template | Fijo por tipo de despliegue. Es la familia: `deploy-openshift`, `deploy-linux`, `deploy-database`, `deploy-api` o `deploy-windows` | Self Service: mapa `deploy_type` → familia |
| Organización | Fijo | Self Service |
| Token | Varía por entorno | Usuario de servicio del ROP en ese AAP |

La familia **no va en el cuerpo**: va en la ruta, como Job Template. El ROP la deduce del `deploy_type`.

## El cuerpo

Es igual para las cinco familias. Los comentarios son solo explicación: el JSON real va sin ellos.

```jsonc
{
  "extra_vars": {

    // --- FIJO: siempre igual ---
    "contract_version": 1,                 // versión de este contrato; la pone el ROP

    // --- FIJO POR APP: definido en el ci.yml del repo; llega con el build ---
    "app_id": "payments_api",              // la unidad que se despliega (un repo = una app)
    "csi_id": "169945",                    // sistema dueño de la app
    "deploy_type": "java_container",       // tipo de despliegue; define el rol en Ansible

    // --- VARIABLE POR BUILD: el ROP lo extrae del build de GitHub Actions ---
    "artifact_url": "artifactory.banamex.com/docker-release/payments-api:1.8.3",
    "artifact_version": "1.8.3",
    "artifact_digest": "sha256:8f31c4a2e7d8...",
    "workflow_run_id": 8723918821,         // build que produjo el artefacto

    // --- VARIABLE POR AMBIENTE: lo pone el ROP según el paso de la promoción ---
    "environment": "uat",                  // dev | sit | uat | perf | prod | cob
    "environment_name": "uat2",            // el ambiente exacto: uat1, uat2, dev3...

    // --- VARIABLE POR LANZAMIENTO: lo pone el ROP ---
    "deploy_action": "deploy",             // deploy | rollback
    "release_id": "PRM-2026-4002",         // release en el ROP
    "requested_by": "aflorez",             // quién lanzó el despliegue

    // --- OPCIONALES: si no aplican, se omiten (no se manda null) ---
    "change_id": "CHG0012345",             // ticket de ServiceNow; obligatorio solo en prod y cob
    "instance_name": "cards",              // solo si la app tiene varias instancias

    "config_artifact": {                   // scripts y archivos que la app necesita para funcionar
      "url": "artifactory.banamex.com/config-release/payments-api/uat/payments-api-config-2.1.0.zip",
      "version": "2.1.0",                  // si viene el bloque, los tres datos son obligatorios
      "digest": "sha256:5b1e9c07a3f2..."
    },

    // --- VARIABLES DE LA APP: Self Service (comunes) + Release Ops Store (de la app) ---
    "app_vars": {
      "JAVA_OPTS": "-Xms512m -Xmx1g",
      "DB_PASSWORD": "<referencia a CyberArk>"   // secretos: solo la referencia, nunca el valor
    }
  }
}
```

## Campo por campo

| Campo | Obligatorio | Fijo o variable | De dónde sale | Cómo llega al ROP |
| --- | --- | --- | --- | --- |
| `contract_version` | Sí | Fijo | Constante | Lo pone el ROP |
| `app_id` | Sí | Fijo por app | `ci.yml` del repo | Con el build de CI |
| `csi_id` | Sí | Fijo por app | `ci.yml` del repo | Con el build de CI |
| `deploy_type` | Sí | Fijo por app | `ci.yml` del repo | Con el build de CI |
| `artifact_url` | Sí | Variable por build | GitHub Actions | El ROP extrae el build y arma la ruta |
| `artifact_version` | Sí | Variable por build | GitHub Actions | El ROP extrae el build |
| `artifact_digest` | Sí | Variable por build | GitHub Actions | El ROP extrae el build |
| `workflow_run_id` | Sí | Variable por build | GitHub Actions | El ROP extrae el build |
| `config_artifact` | Si la app lo usa | Variable por build | GitHub Actions | El ROP extrae el build |
| `environment` | Sí | Variable por ambiente | La promoción | Lo pone el ROP |
| `environment_name` | Sí | Variable por ambiente | La promoción | Lo pone el ROP |
| `deploy_action` | Sí | Variable por lanzamiento | Quien lanza | Lo pone el ROP |
| `release_id` | Sí | Variable por release | El ROP | Lo genera el ROP |
| `requested_by` | Sí | Variable por lanzamiento | Quien lanza | Usuario del ROP |
| `change_id` | Solo en prod y cob | Variable por lanzamiento | ServiceNow | GATR lo valida |
| `instance_name` | Solo si hay varias instancias | Fijo por app y ambiente | Release Ops Store | El ROP lo lee al armar el contrato |
| `app_vars` comunes | Si las hay | Fijo por tipo de despliegue | Self Service | El ROP las lee al armar el contrato |
| `app_vars` de la app | Si las hay | Fijo por app y ambiente | Release Ops Store | El ROP las lee al armar el contrato |

Un campo opcional que no aplica **se omite**. No se manda `null` ni vacío.

## Formatos

| Campo | Formato |
| --- | --- |
| `app_id` | Minúsculas, números y guion bajo |
| `csi_id` | Solo dígitos, como texto: `"169945"` |
| `deploy_type` | Valor del catálogo, con guion bajo: `java_container` |
| `environment` | `dev`, `sit`, `uat`, `perf`, `prod` o `cob` |
| `environment_name` | El entorno más un número: `dev1`, `uat2`. Si solo hay un ambiente de ese entorno, vale igual que `environment` |
| `instance_name` | Corto, en minúsculas, sin repetir la app ni el ambiente: `cards` |
| `artifact_digest`, `config_artifact.digest` | `sha256:` + 64 caracteres hexadecimales |
| `change_id` | `CHG` + 7 dígitos |

## La respuesta y el resultado

AAP responde de inmediato con el número del job. El despliegue sigue corriendo.

```json
{ "job": 4471, "ignored_fields": {}, "status": "pending" }
```

- El ROP guarda `job` junto al `release_id`.
- `ignored_fields` debe venir vacío. Si trae algo, AAP descartó ese dato y lanzó el job sin él.
- Si falta un obligatorio o un valor no es válido, AAP responde `400` y no crea job.

**El resultado llega por webhook.** Cuando el job termina, AAP avisa al ROP de forma asíncrona. El ROP guarda el resultado y, si terminó bien, abre el siguiente ambiente.

Como respaldo, el estado también se puede consultar en `GET .../api/controller/v2/jobs/<job>/`. El campo `status` termina en `successful`, `failed` o `canceled`.

## Reglas

- **Ambientes:** `environment` decide a qué AAP se llama. `environment_name` le dice a ese AAP el destino exacto; el AAP de dev atiende dev1, dev2, dev3 y así.
- **Instancias:** una llamada despliega una app en una instancia. Si la app tiene varias, el ROP manda un contrato por cada una, uno tras otro.
- **Ticket:** `change_id` solo es obligatorio en prod y cob. En los demás ambientes no se pide.
- **Rollback:** la misma llamada con `deploy_action: rollback` y los datos del artefacto (y de la configuración) de la versión a la que se vuelve.
- **Secretos:** nunca en claro, ni en `app_vars` ni en el paquete de configuración. En `app_vars` solo va la referencia a CyberArk.
- **No viajan:** servidores, rutas, usuarios, inventario ni credenciales. Eso vive en AAP.

## Pendientes

- **Formato de la referencia a CyberArk** en `app_vars`. Depende de si el banco usa Central Credential Provider o Conjur.
- **Contenido del webhook** que AAP le manda al ROP al terminar.
- **`instance_name`:** confirmar si sale de Release Ops Store o del `ci.yml`.

## Qué cambió frente a la versión anterior

| Cambio | Antes | Ahora |
| --- | --- | --- |
| Instancias | `instance_id` obligatorio | Sale. Queda `instance_name`, opcional |
| Ambiente exacto | No existía | `environment_name`, obligatorio |
| CSI | No existía | `csi_id`, obligatorio |
| Entornos | dev, sit, uat, perf, prod | Se agrega `cob` |
| `workflow_run_id` | Opcional | Obligatorio |
| `change_id` | En ambientes con ticket | Solo en prod y cob |
| Familias | Cuatro | Cinco: se agrega `deploy-database` |
| Secretos | Referencia a Vault | Referencia a CyberArk |
| Resultado | El ROP consulta el job | AAP avisa por webhook |
