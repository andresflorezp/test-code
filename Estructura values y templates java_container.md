# Estructura del values.yaml y templates de java\_container

Dec 16, 2026 · @Andres Giovanne Florez Perez

## Resumen

Un despliegue de `java_container` en OpenShift se describe con dos piezas: un archivo de valores por ambiente, que es de la aplicación, y un juego de templates, que es igual para todas las aplicaciones.

El ROP lee el values del ambiente, lo combina con lo que guarda Environment Management y envía todo a AAP, donde Ansible lo pasa por los templates y aplica el resultado en el clúster. Reemplaza al par `docker/deployment.json` + `docker/params.dat.<AMBIENTE>` que cada aplicación mantiene hoy.

Hay un archivo por ambiente, con nombre corto: `values-dev.yaml`, `values-sit.yaml`, `values-uat.yaml`. El sitio o el número solo se agregan cuando hay más de uno del mismo tipo: `values-prod-jr.yaml` y `values-prod-qr.yaml`.

## De dónde sale la estructura y por qué

> **[ ESPACIO PARA DIAGRAMA draw.io · 1 ]**
>
> **Título:** Los dos archivos de hoy pasan a templates comunes y un values por ambiente
>
> Cajas a la izquierda (hoy, en cada aplicación): `docker/deployment.json` · `docker/params.dat.AMBIENTE`
>
> Cajas a la derecha (modelo nuevo): `Templates .j2` (rol java_container, repo de Ansible) · `values-ambiente.yaml` (carpeta .deploy/, repo de la app)
>
> Flechas: deployment.json → Templates («la forma de los objetos») · deployment.json → values («valores fijos de la app») · params.dat → values («variables por ambiente»)


Por qué se cambia:

- **Un solo template para todas.** Hoy cada aplicación mantiene su copia de la plantilla, y las copias se desvían.
- **Cada valor bajo su objeto.** La lista plana del `params.dat` no dice a qué pertenece cada dato.
- **Ansible no usa `oc process`.** Aplica objetos con `kubernetes.core.k8s`, así que la plantilla va en Jinja2.

## Quién entrega cada dato

> **[ ESPACIO PARA DIAGRAMA draw.io · 2 ]**
>
> **Título:** El CI entrega el build, el ROP arma el values y AAP lo aplica
>
> Fila principal, de izquierda a derecha: `CI` → `ROP` → `AAP` → `OpenShift`
>
> Entradas del ROP: `.deploy/values` (lee y escribe) · `Env Management` (namespace)
>
> Entradas de AAP: `Inventario Ansible` (endpoint) · `CyberArk` (credenciales)


En el repositorio queda solo lo propio de la aplicación. La imagen y la versión las entrega el CI; el namespace sale de Environment Management y el endpoint del clúster, del inventario.

## Reglas de la estructura

- **Orden fijo:** `global` → `route` → `service` → `deployment` → `autoscaling` → `volumes`.
- **Solo se escribe lo que cambia.** Lo demás toma el valor por defecto del template.
- **Bloque que no está, objeto que no se crea.** Sin `route` no hay Route; sin `autoscaling` no hay HPA.

## Referencia del values

Solo tres datos son obligatorios: `global.name`, `global.project` y un contenedor con su `image`. Todo lo demás es opcional.


Ejemplo de toda la estructura, con valores . El comentario de cada línea dice de dónde sale el valor hoy: `params.dat: VARIABLE` o `deployment.json`.

```yaml
global:
  name: demo-pagos-svc                        # params.dat: APP_NAME
  project: "{{NAMESPACE}}"                    # la pone el ROP desde Environment Management (hoy params.dat: OSE_PROJECT)
  version: "{{MS_POM_VERSION}}"                            # la entrega el CI: versión del POM (hoy params.dat: MS_POM_VERSION)
  labels:
    app.openshift.io/runtime: spring-boot     # deployment.json
    app.kubernetes.io/component: rest         # params.dat: MS_COMPONENT
    app.kubernetes.io/managed-by: banamex     # estándar nuevo (en deployment.json decía otro valor)

route:
  host: demo-pagos-svc-generic-d-os.apps.cluster-dev.example.net   # params.dat: APP_NAME, CHANNEL, ROUTER_HOST_ENV, ROUTER_HOST
  port: http-8080                             # deployment.json
  tls: edge                                   # deployment.json

service:
  ports:
    - http-8080:
        port: 8080                            # deployment.json
        target: 8080                          # deployment.json

deployment:
  replicas: 3                                 # params.dat: MIN_REPLICAS
  rollout:
    type: RollingUpdate                       # deployment.json
    max_surge: 25%                            # deployment.json
    max_unavailable: 0                        # deployment.json
  automount_service_account_token: true       # deployment.json
  pod_annotations:
    vault.hashicorp.com/ca-cert: /certs/ca.crt   # params.dat: HCV_CERT
  containers:
    - demo-pagos-svc:                         # params.dat: APP_NAME
        image: "{{IMAGE}}"                    # la envía el CI (hoy params.dat: IMAGE)
        ports:
          http: 8080                          # deployment.json
        probes:
          liveness:
            path: /actuator/health/liveness   # deployment.json
            initial_delay_seconds: 120        # params.dat: PROBE_DELAY_SECONDS
          readiness:
            path: /actuator/health/readiness  # deployment.json
            initial_delay_seconds: 120        # params.dat: PROBE_DELAY_SECONDS
            period_seconds: 15                # deployment.json
        resources:                            # params.dat
          requests: { memory: 1536Mi, cpu: 200m }
          limits:   { memory: 1536Mi, cpu: 400m }
        env:
          TZ: America/Mexico_City             # params.dat: MS_TZ
          SPRING_PROFILES_ACTIVE: dev         # params.dat: SPRING_PROFILES_ACTIVE
        mounts:
          config:
            path: /usr/app/config/            # deployment.json
            read_only: true

autoscaling:
  name: demo-pagos-svc-hpa                    # params.dat: APP_NAME
  target: demo-pagos-svc                      # params.dat: APP_NAME
  min_replicas: 1                             # deployment.json
  max_replicas: 1                             # deployment.json
  metrics:                                    # deployment.json
    - type: Resource
      resource:
        name: cpu
        target: { type: Utilization, averageUtilization: 80 }

volumes:
  config:
    configMap:
      name: demo-pagos-svc                    # params.dat: APP_NAME
```

### global

Datos comunes a todos los objetos.

```yaml
global:
  name: demo-pagos-svc                        # obligatoria · params.dat: APP_NAME
  project: "{{NAMESPACE}}"                    # obligatoria · la pone el ROP desde Environment Management (hoy params.dat: OSE_PROJECT)
  version: "{{MS_POM_VERSION}}"               # obligatoria · la entrega el CI: versión del POM
  app: demo-pagos                             # opcional · label app; por defecto igual a name
  labels:                                     # opcional · labels extra del Deployment
    app.openshift.io/runtime: spring-boot     # deployment.json
    app.kubernetes.io/component: rest         # params.dat: MS_COMPONENT
    app.kubernetes.io/managed-by: banamex     # estándar nuevo (en deployment.json decía otro valor)
  shared_labels:                              # opcional · labels que van en todos los objetos
    template: maven-spring-boot               # labels de la plantilla en deployment.json
  annotations:                                # opcional · anotaciones del Deployment
    description: Servicio de pagos
```

El label `app.openshift.io/runtime` define el ícono en la consola: `spring-boot`, `java`, `python` o `nodejs`.

### route

La URL hacia afuera del clúster. Puede ser un bloque (una ruta) o una lista con guion (varias).

```yaml
route:                                        # opcional · sin este bloque no se crea la Route
  name: demo-pagos-svc                        # opcional · por defecto global.name; obligatoria si hay varias rutas
  host: demo-pagos-svc-d.apps.cluster-dev.example.net   # host o domain · params.dat: APP_NAME, ROUTER_HOST_ENV, ROUTER_HOST
  # domain: apps.cluster-dev.example.net      # alternativa a host: arma <name>.<domain>
  path: /health                               # opcional · ruta dentro del host
  port: http-8080                             # opcional · por defecto el primer puerto del Service
  tls: edge                                   # opcional · edge (por defecto), passthrough o reencrypt
  insecure_policy: Redirect                   # opcional · Redirect, Allow o None
  destination_ca_certificate: "-----BEGIN CERTIFICATE-----..."   # opcional · solo con reencrypt
  labels:                                     # opcional · diccionario libre
    app: demo-pagos
  annotations:                                # opcional · diccionario libre
    haproxy.router.openshift.io/hsts_header: "max-age=31536000;includeSubDomains;preload"
```

Cuando son varias rutas, `route` se escribe como lista: cada elemento lleva las mismas llaves y su propio `name`. El template genera una Route por elemento.

```yaml
route:                                        # lista · una Route por elemento
  - name: demo-pagos-svc                      # obligatoria cuando hay varias rutas
    host: demo-pagos-svc-d.apps.cluster-dev.example.net
    port: http-8080
    tls: edge
  - name: demo-pagos-svc-health               # cada ruta con un nombre distinto
    host: demo-pagos-svc-d.apps.cluster-dev.example.net
    path: /health                             # opcional · ruta dentro del host
    tls: reencrypt
    destination_ca_certificate: "-----BEGIN CERTIFICATE-----..."   # solo con reencrypt
```

### service

Si no se escribe, el Service expone los puertos del contenedor principal.

```yaml
service:                                      # opcional · por defecto expone los puertos del contenedor principal
  name: demo-pagos-svc                        # opcional · por defecto global.name
  ports:                                      # opcional · lista de nombre: { port, target }
    - http-8080:
        port: 8080                            # deployment.json
        target: 8080                          # deployment.json
  selector:                                   # opcional · labels extra para encontrar los pods
    deploymentConfig: demo-pagos-svc
  session_affinity: ClientIP                  # opcional
  labels:                                     # opcional · diccionario libre
    app: demo-pagos
  annotations:                                # opcional · diccionario libre
    description: Puerto http de la aplicación
```

### deployment

```yaml
deployment:
  replicas: 3                                 # opcional · por defecto 1 · params.dat: MIN_REPLICAS
  rollout:                                    # opcional
    type: RollingUpdate                       # por defecto RollingUpdate
    max_surge: 25%                            # por defecto 25%
    max_unavailable: 0                        # por defecto 0
  selector:                                   # opcional · labels extra del selector
    deploymentConfig: demo-pagos-svc
  pod_labels:                                 # opcional · labels del pod
    deploymentConfig: demo-pagos-svc
  pod_annotations:                            # opcional · aquí van las de Vault o CyberArk
    vault.hashicorp.com/ca-cert: /certs/ca.crt
  service_account: default                    # opcional · por defecto default
  automount_service_account_token: true       # opcional · solo sale si se escribe
  security_context:                           # opcional
    supplementalGroups: [2000000001]
  termination_grace_seconds: 30               # opcional · por defecto 30
  init_containers: []                         # opcional · mismo formato que containers
  containers:                                 # obligatoria · el primero es el principal
    - demo-pagos-svc:                         # el detalle está en «Cada contenedor»
        image: "{{IMAGE}}"
```

### Cada contenedor

La llave del elemento es el nombre del contenedor.

```yaml
- demo-pagos-svc:                             # la llave es el nombre del contenedor
    image: "{{IMAGE}}"                        # obligatoria · la entrega el CI (hoy params.dat: IMAGE)
    image_pull_policy: Always                 # opcional · por defecto Always
    command: ["java"]                         # opcional · reemplaza el de la imagen
    args: ["-jar", "/app/app.jar"]            # opcional · reemplaza los de la imagen
    ports:                                    # opcional · por defecto http: 8080 en el principal
      http: 8080
    probes:                                   # opcional · sin probes, el principal lleva el juego estándar
      liveness:
        path: /actuator/health/liveness       # deployment.json
        initial_delay_seconds: 120            # params.dat: PROBE_DELAY_SECONDS
      readiness:
        path: /actuator/health/readiness      # deployment.json
        initial_delay_seconds: 120            # params.dat: PROBE_DELAY_SECONDS
        period_seconds: 15
        timeout_seconds: 2
        success_threshold: 2
        failure_threshold: 3
      startup:                                # opcional · solo sale si se escribe
        path: /actuator/health/liveness
        period_seconds: 10
        failure_threshold: 30
    resources:                                # opcional · params.dat
      requests: { memory: 1536Mi, cpu: 200m }
      limits:   { memory: 1536Mi, cpu: 400m }
    env:                                      # opcional · VARIABLE: valor
      TZ: America/Mexico_City                 # params.dat: MS_TZ
      POD_NAME:                               # un bloque como valor se usa como valueFrom
        fieldRef: { fieldPath: metadata.name }
    mounts:                                   # opcional · volumen: dónde se monta
      config:
        path: /usr/app/config/
        read_only: true                       # por defecto true
```

Probes que no son HTTP (`exec`, `tcpSocket`): van en `probes.raw` y se copian tal cual. `probes: false` los quita.

### autoscaling

Crea el HorizontalPodAutoscaler (`autoscaling/v2`).

```yaml
autoscaling:                                  # opcional · sin este bloque no se crea el HPA
  name: demo-pagos-svc-hpa                    # opcional · por defecto <name>-hpa
  target: demo-pagos-svc                      # opcional · por defecto global.name
  min_replicas: 3                             # opcional · por defecto 1
  max_replicas: 6                             # obligatoria
  metrics:                                    # opcional · formato autoscaling/v2, se copia tal cual
    - type: Resource
      resource:
        name: cpu
        target: { type: Utilization, averageUtilization: 80 }
```

### volumes

Diccionario `nombre: origen`. El origen se copia tal cual: `configMap`, `secret`, `persistentVolumeClaim`, `projected`, `emptyDir`. El nombre debe coincidir con el que usa `mounts` en el contenedor. El template usa el volumen; no crea el ConfigMap ni el PVC.

```yaml
volumes:                                      # opcional · nombre: origen
  config:                                     # el mismo nombre que usa mounts en el contenedor
    configMap:
      name: demo-pagos-svc
  certs:
    secret:
      secretName: demo-pagos-certs
  nas:
    persistentVolumeClaim:
      claimName: demo-pagos-nas
  tmp:
    emptyDir: {}
```

## Templates

Son cuatro archivos Jinja2, uno por objeto de OpenShift. Viven en `roles/java_container/templates/` y se aplican con `kubernetes.core.k8s`.

| Template | Objeto que genera | Bloques que lee | Cuándo se genera |
| --- | --- | --- | --- |
| `deployment.yml.j2` | Deployment (`apps/v1`) | `global`, `deployment`, `volumes` | Siempre |
| `service.yml.j2` | Service (`v1`) | `global`, `service`, puertos del contenedor principal | Siempre |
| `route.yml.j2` | Route (`route.openshift.io/v1`), una o varias | `global`, `route`, `service` | Solo si existe `route` |
| `horizontalpodautoscaler.yml.j2` | HorizontalPodAutoscaler (`autoscaling/v2`) | `global`, `autoscaling` | Solo si existe `autoscaling` |

Diferencias a propósito frente al `deployment.json` de hoy:

| Cambio | Motivo |
| --- | --- |
| `app.kubernetes.io/managed-by` pasa a `banamex` | Decisión del equipo |
| La Route usa `route.openshift.io/v1` en vez de `v1` | Es el tipo real en OpenShift 4; Ansible no acepta el antiguo |
| Se quita `triggers` | Es de `DeploymentConfig`; en un Deployment no hace nada |
| Los puertos del contenedor llevan nombre | No cambia el comportamiento |
| El pod lleva el label `version` | Trazabilidad |

## Qué no va en el values

El values vive en Git, así que nunca lleva secretos, y la imagen no se escribe a mano.

Tampoco van en el values del repositorio dos datos del ambiente: el namespace, que guarda Environment Management, y el endpoint del clúster de OpenShift, que va en el inventario de Ansible.

## Cómo se valida

`conversion.py` convierte el formato actual al nuevo y comprueba que el resultado sea equivalente a lo que se despliega hoy.

```bash
python conversion.py convertir docker                   # deployment.json + params.dat  ->  .deploy/values-<ambiente>.yaml
python conversion.py generar .deploy/values-dev.yaml    # values + templates  ->  objetos en generado/
python conversion.py comparar docker                    # compara campo por campo lo de hoy contra lo nuevo
```
