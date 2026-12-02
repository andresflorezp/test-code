# Propuesta para CI: despliegue de ConfigMaps en OpenShift

Aplica al tipo de despliegue `package_copy_configmap`. Los valores de los ejemplos son inventados.

## Resumen

Hoy Jenkins empaqueta el repo completo y RLM saca de ahí, con `awk` y `sed`, el comando que debe ejecutar. Con Ansible eso sobra: **CI solo tiene que publicar en Artifactory los archivos de configuración**. El comando, el login y el destino los pone la plataforma.

## Qué cambia

| | Hoy (Jenkins + RLM) | Propuesta (GitHub Actions + ROP + AAP) |
| --- | --- | --- |
| Qué se empaqueta | El repo completo | Solo los manifiestos de ConfigMap, uno por ambiente |
| Dónde queda el paquete | Enterprise Build | Artifactory |
| Quién define el comando | El repo, en `deploy/deploy.cmd.<AMBIENTE>` | El rol de Ansible |
| Quién define el proyecto | El repo, escrito dentro de `deploy.cmd` y del archivo de control | Release Ops Store; viaja en el contrato |
| Quién define el clúster | El archivo de control y las propiedades de RLM | Release Ops Store; viaja en el contrato |
| Login a OpenShift | Scripts de RLM, con clave de CyberArk | `oc login` desde Ansible, con credencial de CyberArk |

## Qué necesitamos de CI

### 1. El paquete

Un zip por build, publicado en Artifactory, con los manifiestos de todos los ambientes:

```text
<app>-config-<versión>.zip
├── GT1ECSDEV1/application-GT1ECSDEV1.yml
├── GT1ECSSIT1/application-GT1ECSSIT1.yml
├── GT1ECSUAT1/application-GT1ECSUAT1.yml
└── ...
```

- **Un solo zip para todos los ambientes.** Así el mismo paquete, con el mismo digest, es el que se promueve de dev a prod.
- **Se mantienen las carpetas y los nombres de archivo de hoy.** El manifiesto usa el nombre del ambiente por dentro (`application-GT1ECSDEV1.yaml`), así que renombrar puede afectar a la app.
- **Ya no van** `deploy/deploy.cmd.*` ni el archivo de control. Ansible no los lee.
- **Sin secretos** dentro de los manifiestos.
- **Sin `namespace`** en el `metadata` del manifiesto. El proyecto lo pone Ansible.

### 2. Los datos del build

Son los mismos del contrato para cualquier app. No hay campos nuevos para CI.

| Dato | De dónde sale |
| --- | --- |
| `app_id`, `csi_id` | `ci.yml` del repo |
| `deploy_type` | `ci.yml` del repo, con el valor `package_copy_configmap` |
| `artifact_url`, `artifact_version`, `artifact_digest` | El zip publicado en Artifactory |
| `workflow_run_id` | El build de GitHub Actions |

En este tipo de despliegue **el artefacto es el zip de configuración**. Por eso va en `artifact_url` y no se usa `config_artifact`.

## Qué NO tiene que enviar CI

El proyecto, el endpoint del clúster, el archivo de cada ambiente, el comando `oc` y las credenciales. Eso lo resuelven el ROP y AAP.

## Qué agrega el ROP en el contrato

Tres datos, por app y por ambiente. Se guardan en **Release Ops Store** y viajan en `app_vars`.

```json
"app_vars": {
  "ocp_api_url": "https://api.cluster-demo-d.ecs.example.net:6443",
  "ocp_namespace": "gcb-mex-demo-d-000000",
  "config_file": "GT1ECSDEV1/application-GT1ECSDEV1.yml"
}
```

| Dato | Qué es | Por qué no va en Self Service |
| --- | --- | --- |
| `ocp_api_url` | Endpoint del clúster donde está el proyecto | Cambia por app y por ambiente: una misma app usa clústeres distintos |
| `ocp_namespace` | Proyecto de OpenShift | Es propio de cada app y ambiente |
| `config_file` | Ruta del manifiesto dentro del zip | Depende del nombre del ambiente de cada app |

Self Service queda solo para lo que sea igual en todas las apps de este tipo.

## Qué hace Ansible

1. Descarga el zip de Artifactory y valida el digest.
2. Toma la credencial de OpenShift desde CyberArk.
3. `oc login` al endpoint (`ocp_api_url`).
4. `oc apply -n <ocp_namespace> -f <config_file>`.
5. Verifica que el ConfigMap quedó aplicado.
6. Cierra la sesión y avisa el resultado al ROP por webhook.

## Qué hay que ajustar en el contrato

- **Regla "no viajan servidores ni rutas".** Hoy el contrato dice que el destino vive en AAP. Para OpenShift esta propuesta manda el endpoint y el proyecto en `app_vars`. Hay que agregar esa excepción o decidir que vivan en el inventario de AAP.
- **`config_artifact`** queda para las apps que despliegan un artefacto y además necesitan configuración. En un ConfigMap no se usa.

## Pendientes por decidir

- **Repos con varios ConfigMaps.** Hay repos con una carpeta por componente (por ejemplo `acmt` y `ccp`), cada una con su ConfigMap. Hay que definir si es un zip y un `app_id` por componente, o un solo zip con todos.
- **Versión y rollback.** Hoy el manifiesto trae la anotación `ConfigMapVersion` y RLM guarda una copia del ConfigMap anterior. Propuesta: la versión es la del artefacto y el rollback es volver a desplegar el zip anterior. Falta confirmar si la anotación se conserva.
- **Reinicio de la app.** Confirmar si después de aplicar el ConfigMap hay que reiniciar los pods o la app lo toma sola.
- **Nombres de ambiente.** El contrato usa `dev1`, `uat2`; los repos usan `GT1ECSDEV1`. Con `config_file` explícito no hace falta renombrar, pero Release Ops Store debe tener la equivalencia.
- **Formato de la credencial de CyberArk** para el login (pendiente general del contrato).
