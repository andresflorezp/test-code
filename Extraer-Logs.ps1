<#
Extraer-Logs.ps1 - saca lo importante de los logs de RLM sin guardar ningun log.

Que hace
  1. Lee el CSV del historial de RLM (el mismo que se carga en "Actividad RLM").
  2. Elige UN log por job + ambiente + paso: el mas reciente que termino bien.
  3. Lee cada log en memoria, con tu sesion de Windows, varios a la vez.
  4. Escribe dos CSV:
       resumen-logs.csv            job, ambiente, paso, origen, dato, valor   (se carga en Actividad RLM)
       resumen-logs-variables.csv  una fila por variable: si es comun o propia de cada app

Que NO hace
  - No guarda los logs en disco: se leen y se descartan.
  - No copia contrasenas, tokens ni llaves: de las variables con nombre de secreto solo queda el nombre.
    Tampoco copia enlaces firmados, correos ni usuario:clave de una URL.
  - No instala nada. Funciona con Windows PowerShell 5.1 o PowerShell 7.

Uso
  .\Extraer-Logs.ps1 historial.csv -Componentes OPENSHIFT -Probar 5    # primero: 5 logs, resultado en pantalla
  .\Extraer-Logs.ps1 historial.csv -Componentes OPENSHIFT              # toda la ola de OpenShift
  .\Extraer-Logs.ps1 historial.csv -Jobs jobs.txt                      # solo los jobs de esa lista (uno por linea)
  .\Extraer-Logs.ps1 -LogLocal un-log.txt                              # probar sobre un log ya guardado, sin red

Si RLM pide inicio de sesion, usa tu API key de RLM:
  .\Extraer-Logs.ps1 historial.csv -Componentes OPENSHIFT -Probar 5 -ConToken
  Te la pide en pantalla sin mostrarla. No se guarda en ningun archivo ni queda en el historial de comandos.
  (Tambien la toma de la variable de entorno RLM_TOKEN si ya existe en esa ventana.)

Si RLM tampoco acepta el API key para los logs, usa la sesion que ya tienes abierta en el navegador:
  .\Extraer-Logs.ps1 historial.csv -Componentes OPENSHIFT -Probar 5 -ConCookie
  Como sacar la cookie: en el navegador con RLM abierto, F12 > Network (Red) > recarga la pagina > clic en la primera
  peticion a RLM > Request Headers > copia TODO el valor de "Cookie:". Se pega en pantalla sin mostrarse.
  No se guarda en ningun archivo. Si la sesion vence a mitad de camino, el script para y se relanza con una cookie nueva.

Por defecto guarda solo lo que sirve para migrar (destino, tipo, variables de la app, objetos). Lo interno de RLM
(URLs de Jenkins, Enterprise Build, Radiator, Jira, pivote, tickets) se descarta. Con -Todo se guarda todo.

La primera vez lee todo el historial y guarda la lista de logs elegidos (resumen-logs.elegidos.csv). Las siguientes
veces arranca de inmediato con esa lista, mientras no cambien el CSV ni los filtros. Con -SinCache la vuelve a armar.

Se puede cortar y volver a lanzar: sigue donde iba (resumen-logs.hechos.txt).
Si PowerShell no deja correr el archivo:  powershell -ExecutionPolicy Bypass -File .\Extraer-Logs.ps1 historial.csv ...
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)][string]$Historial,
    [string]$Salida = 'resumen-logs.csv',
    [string]$Jobs,
    [string]$Pasos = 'deploy|request inputs',
    [string]$Componentes,
    [int]$Probar = 0,
    [int]$Hilos = 4,
    [int]$TimeoutSeg = 60,
    [int]$Reintentos = 2,
    [string]$LogLocal,
    [switch]$ConToken,
    [switch]$ConCookie,
    [switch]$SinCache,
    [switch]$Todo
)

# ============================== que se saca de cada log ==============================
# Va en un bloque aparte para poder cargarlo tambien en los procesos que leen en paralelo.
$Lib = {
    # Nombres de variable que son secretos: del log solo queda el nombre, nunca el valor.
    $script:SECRETO = 'PSWD|PASS|PWD|SECRET|TOKEN|CRED|PRIVATE|_KEY|KEY_|AES|IV_HEX|FEDKEY|APIKEY|AUTH|SIGNATURE|BEARER'
    $script:NO_SECRETO = '^(HCV_DEFAULT_SECRET|HCV_ROLE|HCV_CERT|HCV_COMPONENT|CITI_CERTS?_PATH)$'
    $script:RE_HOST = '(?<![\w.-])([A-Za-z0-9][\w-]*(?:\.[\w-]+)*\.nsroot\.net)(?::(\d{2,5}))?'
    $script:RE_FIRMA = '\?[^\s''"]*(?:AWSAccessKeyId|Signature|X-Amz-|token=|apikey=)[^\s''"]*'
    $script:RE_OBJ = '\b((?:deployment(?:config)?(?:\.apps(?:\.openshift\.io)?)?|configmap|route(?:\.route\.openshift\.io)?|service|imagestream(?:\.image\.openshift\.io)?|statefulset(?:\.apps)?|cronjob(?:\.batch)?|horizontalpodautoscaler(?:\.autoscaling)?)/[\w.-]+)\s+(created|configured|unchanged|patched|updated|replaced)'
    $script:RE_CMD = '(?<![\w/-])(oc (?:apply|create|replace|rollout|set image|process|new-app|tag|import-image|delete|patch|login)|wsadmin(?:\.sh)?|sqlplus|bteq|tdload|AppManage|bwadmin|tibemsadmin|wlst(?:\.sh)?|mongo(?:sh|import)?|sqlcmd|msbuild|apigeetool|air (?:project|object|tag)|kubectl \w+|helm \w+)(?![\w-])'
    $script:IGNORAR = '^(ss_transport|tmp_tech_stack_.*|instance_.*|version_(tag|id)_.*|VL_.*|RPM_CHANNEL_ROOT|AUTOMATION_DIR|ext|cmd|shebang|dns|ip_address|os_type_.*|agent_type_.*|os_platform|id|md5|instance_path)$'
    $script:DE_RLM = '^(tech_stacks|request_.*|EBbuildType|RPM_.*|REQUEST_.*|ENVIRONMENT_STAGE|Promotion_Environment|MCD_SCAN_BUILDID)$'
    $script:MAX_VALOR = 300
    # Configuracion comun de RLM: igual en todos los jobs, no es de la app
    $script:PLATAFORMA = '^(CITI_EB_.*|CITI_ARTIFACTORY_.*|ARTIFACTORY_.*|EAR_ARTIFACTORY.*|CITI_RADIATOR.*|CITI_GATING.*|CITI_GRAFEAS.*|CITI_JIRA.*|CITI_DRIFT.*|CITI_INTEGRATION.*|CITI_JENKINS.*|CITI_DOCKER_ART_.*|CITI_GENERIC_ART_.*)$'
    # Propiedades que solo le sirven a RLM para correr: no se migran
    $script:RUIDO_PROP = '^(CITI_DEST_SCRIPT|CITI_OPENSHIFT_HOME|CITI_OPENSHIFT_USERNAME|CITI_SERVER|script_.*|Promotion_Script|calling_request|CHANNEL_ROOT|CITI_DEPLOYMENT_STATUS|CITI_DEPLOY_CONTENT|CITI_BUILDID|CITI_SNOW_.*|CITI_TARGET_SNOW_SYS|CITI_UAT_CHANGE|ServiceNow_ChangeID|CITI_CHANGE_NUMBER|CITI_GREEN_ZONE_.*|app_route_options?)$'

    function EsRuido([string]$origen, [string]$k) {
        if ($origen -eq 'plataforma_rlm') { return ($k -notmatch '^CITI_(DOCKER|GENERIC)_ART_REGISTRY_') }      # de la plataforma solo importan los registros por ambiente
        if ($origen -eq 'propiedad_rlm') { return ($k -match $script:RUIDO_PROP) }
        if ($origen -eq 'rlm') { return ($k -notmatch '^(tech_stack|clave_desde_cyberark|servidor_destino_rlm)$') }
        if ($origen -eq 'openshift') { return ($k -match '^(version_.*|comando)$') }
        return $false
    }
    $ProgressPreference = 'SilentlyContinue'      # sin barra de progreso: en PowerShell 5.1 vuelve lentisimas las descargas

    function Limpiar([string]$nombre, [string]$valor) {
        # Devuelve el valor ya sin nada sensible, o $null si no se debe copiar.
        $v = ("$valor").Trim().Trim("'").Trim('"').Trim()
        if (-not $v) { return $null }
        if ($v -match '^[*xX\-]+$') { return $null }
        if ($nombre -and ($nombre -match $script:SECRETO) -and ($nombre -notmatch $script:NO_SECRETO)) { return '(secreto: no se copia)' }
        $v = $v -replace $script:RE_FIRMA, ''
        $v = $v -replace '(://)[^/\s:@]+:[^/\s@]+@', '$1'
        $v = $v -replace '(--?(?:token|password|pwd|p)[= ])\S+', '$1***'
        if (($v -notmatch '^(http|/)') -and ($v -notmatch '@zippkg')) { $v = $v -replace '[\w.+-]+@[\w-]+(?:\.[\w-]+)+', '(correo)' }
        if ($v -match '^https?://') { $v = ($v -split '\?')[0] }
        if ($v -cmatch '^(?:[A-Fa-f0-9]{32,}|[A-Za-z0-9+/=]{40,})$') { return '(parece una llave: no se copia)' }
        if ($v.Length -gt $script:MAX_VALOR) { return '(valor largo: no se copia)' }
        return $v
    }

    function Extraer([string]$texto, [string]$componente, [bool]$todo) {
        # Devuelve una lista de filas @(origen, dato, valor), sin repetidos y en orden.
        $out = @(); $seen = @{}; $hosts = @{}; $cmds = @{}; $objs = @()
        $pref = ("$componente").Trim() + '_'
        $estado = ''
        $ambPaquete = @(); $plantillas = @(); $otros = @()

        foreach ($raw in ($texto -split "`r?`n")) {
            $ln = $raw
            if ($ln.Length -gt 6000) { $ln = $ln.Substring(0, 6000) }
            $ln = $ln -replace '^\s*\d\d:\d\d:\d\d\|[A-Z]+>\s?', ''
            $ln = ($ln -replace '^\d+_\d+\s+-\s+', '').Trim()
            if (-not $ln -or $ln -eq '-private-') { continue }
            $nuevas = @()

            # --- bloque: contenido de params.dat ---
            if ($ln -match 'Displaying the contents of file\s*:\s*(params\.dat[\w.-]*?)=*\s*$') {
                $estado = 'params'
                $nuevas += , @('params_dat', '(archivo)', $Matches[1])
            }
            elseif ($estado -eq 'params' -and $ln -cmatch '^([A-Za-z][A-Za-z0-9_]{1,60})=(.*)$') {
                $nuevas += , @('params_dat', $Matches[1], (Limpiar $Matches[1] $Matches[2]))
            }
            elseif ($estado -eq 'params' -and -not ($ln.StartsWith('DEBUG:') -or $ln.StartsWith('#'))) {
                # continuacion de un valor largo
            }
            else {
                if ($estado -eq 'params') { $estado = '' }

                $hecho = $false
                # --- linea del deployment.ctl ---
                if ($ln -match 'CTL file Deployment') { $estado = 'ctl'; $hecho = $true }
                elseif ($estado -eq 'ctl') {
                    $f = $ln -split '\|'
                    if ($f.Count -ge 6 -and $f[0] -match '^[A-Za-z0-9_-]+$' -and $f[1] -notmatch ' ') {
                        $nom = @('ambiente', 'tipo', 'proyecto', 'cluster', 'plantilla', 'archivo_params')
                        for ($i = 0; $i -lt 6; $i++) { $nuevas += , @('ctl', $nom[$i], (Limpiar '' $f[$i])) }
                        $estado = ''; $hecho = $true
                    }
                    elseif (-not $ln.StartsWith("'") -and $ln -notmatch '->') { $estado = '' }
                }

                # --- lista de archivos del paquete ---
                if (-not $hecho -and $ln -match 'Files available in the package') { $estado = 'archivos'; $hecho = $true }
                elseif (-not $hecho -and $estado -eq 'archivos') {
                    if ($ln.StartsWith('/') -and $ln -notmatch ' ') {
                        $base = ($ln -split '/')[-1]
                        if ($base -match '^(?:params\.dat\.|application-)([A-Za-z0-9_]+?)(?:\.ya?ml|\.properties)?$') { if ($ambPaquete -notcontains $Matches[1]) { $ambPaquete += $Matches[1] } }
                        elseif ($base -match '^deployment[\w.-]*\.(json|ya?ml)$') { if ($plantillas -notcontains $base) { $plantillas += $base } }
                        elseif ($base -and ($otros -notcontains $base) -and $otros.Count -lt 25) { $otros += $base }
                        $hecho = $true
                    }
                    else { $estado = '' }
                }

                if (-not $hecho) {
                    # --- variables ---
                    if ($ln -match '^Transfer Properties\s*:\s*([A-Za-z][\w.-]{1,90})\s*,\s*(.*)$') {
                        $nuevas += , @('plataforma_rlm', $Matches[1], (Limpiar $Matches[1] $Matches[2]))
                    }
                    elseif ($ln -match '^(?:(get_local_params|Properties|User Inputs)\s*:\s*)?([A-Za-z][\w.-]{1,90})\s*=>\s*(.*)$') {
                        $tipo = $Matches[1]; $k = $Matches[2]; $val = $Matches[3]
                        if ($pref -ne '_' -and $k.Length -gt $pref.Length -and $k.Substring(0, $pref.Length) -ieq $pref) { $k = $k.Substring($pref.Length) }
                        if ($k -notmatch $script:IGNORAR) {
                            $origen = 'propiedad_rlm'
                            if ($k -match $script:PLATAFORMA) { $origen = 'plataforma_rlm' }
                            if ($tipo -eq 'User Inputs' -or $k -match $script:DE_RLM) { $origen = 'rlm' }
                            $nuevas += , @($origen, $k, (Limpiar $k $val))
                        }
                    }
                    elseif ($ln.StartsWith('Target Servers:')) {
                        foreach ($m in [regex]::Matches(($ln -split '=>')[0], $script:RE_HOST, 'IgnoreCase')) { $nuevas += , @('rlm', 'servidor_destino_rlm', $m.Groups[1].Value.ToLower()) }
                    }
                    elseif ($ln -match 'CyberArk Password') { $nuevas += , @('rlm', 'clave_desde_cyberark', 'si') }
                    else {
                        # --- lineas sueltas ---
                        if ($ln -match 'logged in Project\s*:\s*(\S+)') { $nuevas += , @('openshift', 'proyecto_login', (Limpiar '' $Matches[1])) }
                        if ($ln -match 'logged in URL\s*:\s*(\S+)') { $nuevas += , @('openshift', 'cluster_login', (Limpiar '' $Matches[1])) }
                        if ($ln -match '^Client Version\s*:\s*(\S+)') { $nuevas += , @('openshift', 'version_cliente_oc', $Matches[1]) }
                        if ($ln -match '^Kubernetes Version\s*:\s*(\S+)') { $nuevas += , @('openshift', 'version_kubernetes', $Matches[1]) }
                        if ($ln -match '(?:Deployment for Tech Stack\s*:|Final techstack value)\s*(\w+)') { $nuevas += , @('rlm', 'tech_stack', $Matches[1]) }
                        if ($ln -match 'Retrieved CITI_EB_PACKAGE_URL\s*:\s*(\S+)') { $nuevas += , @('rlm', 'paquete_eb', (Limpiar '' $Matches[1])) }
                        if ($ln -match '^Engine Host\s*:\s*(\S+)') { $nuevas += , @('rlm', 'servidor_rlm', $Matches[1]) }
                        # ecs: oc process ... | oc apply -f -     cm: oc ... apply -f AMB/application-AMB.yml
                        if ($ln -match '(?:^|DEBUG:\s*|\|\s*)oc\s' -and $ln -match '\sapply\s+-f\s+\S') {
                            $nuevas += , @('openshift', 'comando_despliegue', (Limpiar '' ($ln -replace '^DEBUG:\s*', '')))
                        }
                        # cm: RLM guarda una copia del ConfigMap actual antes de aplicar el nuevo
                        if ($ln -match 'CONFIGMAPS BACKUP CAN BE PERFORMED|Creating ConfigMaps backup') { $nuevas += , @('openshift', 'respaldo_antes_de_aplicar', 'si') }
                        foreach ($m in [regex]::Matches($ln, $script:RE_OBJ, 'IgnoreCase')) {
                            $o = $m.Groups[1].Value + ' (' + $m.Groups[2].Value.ToLower() + ')'
                            if ($objs -notcontains $o) { $objs += $o }
                        }
                        foreach ($m in [regex]::Matches($ln, $script:RE_CMD)) {
                            $c = $m.Groups[1].Value -replace '\s+', ' '
                            if ($cmds.ContainsKey($c)) { $cmds[$c]++ } else { $cmds[$c] = 1 }
                        }
                        if ($ln -notmatch '^(Engine Host|Request Run Data|Detailed Logs)') {
                            foreach ($m in [regex]::Matches($ln, $script:RE_HOST, 'IgnoreCase')) {
                                $h = $m.Groups[1].Value.ToLower(); if ($m.Groups[2].Success) { $h += ':' + $m.Groups[2].Value }
                                if ($hosts.ContainsKey($h)) { $hosts[$h]++ } else { $hosts[$h] = 1 }
                            }
                        }
                    }
                }
            }

            foreach ($n in $nuevas) {
                if ($n[2] -and $out.Count -lt 600 -and ($todo -or -not (EsRuido $n[0] $n[1]))) {
                    $key = $n[0] + [char]1 + $n[1] + [char]1 + $n[2]
                    if (-not $seen.ContainsKey($key)) { $seen[$key] = 1; $out += , $n }
                }
            }
        }

        $fin = @()
        if ($ambPaquete.Count) { $fin += , @('paquete', 'ambientes_del_paquete', ($ambPaquete -join ', ')) }
        if ($plantillas.Count) { $fin += , @('paquete', 'plantillas', ($plantillas -join ', ')) }
        if ($otros.Count) { $t = ($otros -join ', '); if ($t.Length -gt 300) { $t = $t.Substring(0, 300) }; $fin += , @('paquete', 'otros_archivos', $t) }
        foreach ($o in ($objs | Select-Object -First 30)) { $fin += , @('openshift', 'objeto', $o) }
        foreach ($e in ($cmds.GetEnumerator() | Sort-Object -Property Value -Descending | Select-Object -First 12)) {
            $org = 'rlm'; if ($e.Key -match '^(oc |kubectl|helm)') { $org = 'openshift' }
            $fin += , @($org, 'comando', ('{0} (x{1})' -f $e.Key, $e.Value))
        }
        foreach ($e in ($hosts.GetEnumerator() | Sort-Object -Property Value -Descending | Select-Object -First 15)) { $fin += , @('rlm', 'servidor_mencionado', $e.Key) }
        foreach ($n in $fin) {
            $key = $n[0] + [char]1 + $n[1] + [char]1 + $n[2]
            if ($n[2] -and -not $seen.ContainsKey($key) -and ($todo -or -not (EsRuido $n[0] $n[1]))) { $seen[$key] = 1; $out += , $n }
        }
        return , $out
    }

    function LineaCsv($campos) {
        return (($campos | ForEach-Object { '"' + ("$_" -replace '"', '""') + '"' }) -join ',')
    }

    function LeerLog([string]$url, [int]$timeout, [int]$reintentos, [string]$token, [string]$cookie) {
        # Lee el log en memoria con la sesion de Windows. Devuelve @{texto=...} o @{error=...}
        $ultimo = ''
        for ($i = 0; $i -le $reintentos; $i++) {
            try {
                $destino = $url
                if ($token -and $url -match '^https://') {          # el API key de RLM va como parametro, y solo por https
                    $sep = '?'; if ($url.Contains('?')) { $sep = '&' }
                    $destino = $url + $sep + 'token=' + [uri]::EscapeDataString($token)
                }
                $op = @{ Uri = $destino; UseBasicParsing = $true; TimeoutSec = $timeout; ErrorAction = 'Stop' }
                if ($cookie -and $url -match '^https://') {
                    # La sesion del navegador, solo por https. Va en una sesion web con sus cookies: en Windows PowerShell 5.1
                    # el encabezado Cookie puesto a mano se ignora.
                    $hostUrl = ([uri]$url).Host
                    if (-not $script:Sesiones) { $script:Sesiones = @{} }
                    if (-not $script:Sesiones.ContainsKey($hostUrl)) {
                        $ses = New-Object Microsoft.PowerShell.Commands.WebRequestSession
                        foreach ($par in ($cookie -split ';')) {
                            $par = $par.Trim(); $ig = $par.IndexOf('=')
                            if ($ig -gt 0) {
                                try { $ses.Cookies.Add((New-Object System.Net.Cookie ($par.Substring(0, $ig).Trim(), $par.Substring($ig + 1).Trim(), '/', $hostUrl))) } catch { }
                            }
                        }
                        $ses.UseDefaultCredentials = $true
                        $script:Sesiones[$hostUrl] = $ses
                    }
                    $op.WebSession = $script:Sesiones[$hostUrl]
                }
                elseif ($url -match '^https://') { $op.UseDefaultCredentials = $true }      # la sesion de Windows solo viaja por https
                $r = Invoke-WebRequest @op
                $c = $r.Content
                if ($c -is [byte[]]) { $c = [System.Text.Encoding]::UTF8.GetString($c) }
                $c = "$c"
                $cab = $c; if ($cab.Length -gt 600) { $cab = $cab.Substring(0, 600) }
                if ($cab -match '<html' -and $cab -match 'login|sign in|sso|saml') {
                    # a donde termino la peticion y que devolvio, sin contenido: sirve para saber por que no entro
                    $fin = ''; try { $fin = "$($r.BaseResponse.ResponseUri)" } catch { }
                    if (-not $fin) { try { $fin = "$($r.BaseResponse.RequestMessage.RequestUri)" } catch { } }
                    $fin = ($fin -split '\?')[0]
                    $tit = ''; if ($c -match '<title[^>]*>\s*([^<]{1,60})') { $tit = $Matches[1].Trim() }
                    return @{ error = 'pide login (devolvio una pagina de inicio de sesion)'; detalle = ("termino en: {0} | titulo: {1} | tipo: {2}" -f $fin, $tit, (@($r.Headers['Content-Type']) -join ',')) }
                }
                return @{ texto = $c }
            }
            catch {
                $codigo = 0
                try { $codigo = [int]$_.Exception.Response.StatusCode } catch { }
                if ($codigo) { $ultimo = "HTTP $codigo" } else { $m = "$($_.Exception.Message)"; if ($token) { $m = $m.Replace($token, '***').Replace([uri]::EscapeDataString($token), '***') }; if ($cookie) { $m = $m.Replace($cookie, '***') }; if ($m.Length -gt 120) { $m = $m.Substring(0, 120) }; $ultimo = $m }
                if (@(401, 403, 404, 410) -contains $codigo) { break }
                Start-Sleep -Milliseconds (1500 * ($i + 1))
            }
        }
        return @{ error = $ultimo }
    }
}

# ============================== trabajo de un grupo de logs ==============================
$Trabajo = {
    param($items, $parteCsv, $parteHechos, $timeout, $reintentos, $enPantalla, $token, $cookie, $todo, $libTxt)
    # En segundo plano las funciones llegan como texto (por la linea de comandos no caben: Windows la limita)
    if ($libTxt) { . ([scriptblock]::Create($libTxt)) }
    $ok = 0; $err = 0; $n = 0; $loginSeguidos = 0
    foreach ($it in $items) {
        $n++
        $base = @($it.job, $it.componente, $it.aplicacion, $it.ambiente, $it.paso, $it.request_id)
        $r = LeerLog $it.url $timeout $reintentos $token $cookie
        if ($r.error) {
            $err++
            if ($r.error -match 'pide login') { $loginSeguidos++ } else { $loginSeguidos = 0 }
            if ($enPantalla) { Write-Output ("`n== {0} - {1} - {2}`n   NO SE PUDO LEER: {3}" -f $it.job, $it.ambiente, $it.paso, $r.error); if ($r.detalle) { Write-Output ('   ' + $r.detalle) }; Write-Output ('   se pidio: ' + (($it.url -split '\?')[0])) }
            elseif ($r.error -notmatch 'pide login') { Add-Content -LiteralPath $parteCsv -Encoding UTF8 -Value (LineaCsv ($base + @('', '(no se pudo leer)', $r.error))) }
            Write-Output ("#ERR " + $r.error)
            if ($loginSeguidos -ge 5 -and -not $enPantalla) { Write-Output '#SESION'; break }      # la sesion vencio: no seguir golpeando el servidor
        }
        else {
            $ok++; $loginSeguidos = 0
            $datos = Extraer $r.texto $it.componente ([bool]$todo)
            $r = $null
            if ($enPantalla) {
                Write-Output ("`n== {0} - {1} - {2}" -f $it.job, $it.ambiente, $it.paso)
                foreach ($d in $datos) { Write-Output ('   {0,-15} {1,-28} {2}' -f $d[0], $d[1], $d[2]) }
                if (-not $datos.Count) { Write-Output '   (el log no trae ninguno de los datos que se buscan)' }
            }
            else {
                $lineas = @()
                foreach ($d in $datos) { $lineas += (LineaCsv ($base + $d)) }
                if (-not $lineas.Count) { $lineas += (LineaCsv ($base + @('', '(sin datos)', ''))) }
                Add-Content -LiteralPath $parteCsv -Encoding UTF8 -Value $lineas
                Add-Content -LiteralPath $parteHechos -Encoding UTF8 -Value $it.url
            }
        }
        if (-not $enPantalla -and ($n % 10 -eq 0 -or $n -eq $items.Count)) { Write-Output ("#AVANCE {0} {1} {2}" -f $n, $ok, $err) }
    }
    Write-Output ("#FIN {0} {1}" -f $ok, $err)
}

# ============================== resumen: que es comun y que es de cada app ==============================
function Resumir([string]$salida) {
    $por = @{}
    Import-Csv -LiteralPath $salida -Encoding UTF8 | ForEach-Object {
        $o = $_.origen; $d = $_.dato
        if (@('propiedad_rlm', 'plataforma_rlm', 'params_dat') -contains $o -and $d -and -not $d.StartsWith('(')) {
            $k = $o + [char]1 + $d
            if (-not $por.ContainsKey($k)) { $por[$k] = @{ origen = $o; dato = $d; jobs = @{}; vals = @{} } }
            $x = $por[$k]
            if (-not $x.jobs.ContainsKey($_.job)) { $x.jobs[$_.job] = @{} }
            if (-not $x.jobs[$_.job].ContainsKey($_.ambiente)) { $x.jobs[$_.job][$_.ambiente] = @{} }
            $x.jobs[$_.job][$_.ambiente][$_.valor] = 1
            if ($x.vals.ContainsKey($_.valor)) { $x.vals[$_.valor]++ } else { $x.vals[$_.valor] = 1 }
        }
    }
    $todos = @{}
    foreach ($x in $por.Values) { foreach ($j in $x.jobs.Keys) { $todos[$j] = 1 } }
    $filas = foreach ($x in $por.Values) {
        $vals = @($x.vals.GetEnumerator() | Sort-Object -Property Value -Descending)
        $porAmb = $false; $firmas = @{}
        foreach ($j in $x.jobs.Keys) {
            $envs = $x.jobs[$j]; $dist = @{}; $partes = @()
            foreach ($a in ($envs.Keys | Sort-Object)) {
                foreach ($v in $envs[$a].Keys) { $dist[$v] = 1 }
                $partes += ($a + '=' + (($envs[$a].Keys | Sort-Object) -join '|'))
            }
            if ($dist.Count -gt 1) { $porAmb = $true }
            $firmas[($partes -join ';')] = 1
        }
        $entreApps = ($vals.Count -gt 1 -and $firmas.Count -gt 1)
        if ("$($vals[0].Key)".StartsWith('(secreto')) { $sug = 'CyberArk (es un secreto)' }
        elseif ($x.origen -eq 'plataforma_rlm') { $sug = 'Self Service o fijo en AAP (configuracion de la plataforma)' }
        elseif (-not $entreApps -and -not $porAmb) { $sug = 'Self Service (igual para todas las apps)' }
        elseif (-not $entreApps -and $porAmb) { $sug = 'Self Service por ambiente (igual para todas, cambia por ambiente)' }
        else { $sug = 'Release Ops Store (propia de cada app)' }
        $siNo = @{ $true = 'si'; $false = 'no' }
        [pscustomobject]@{
            variable            = $x.dato
            origen              = $x.origen
            jobs_que_la_tienen  = $x.jobs.Count
            de_cuantos_jobs     = $todos.Count
            valores_distintos   = $vals.Count
            cambia_entre_apps   = $siNo[$entreApps]
            cambia_por_ambiente = $siNo[$porAmb]
            sugerencia          = $sug
            valor_mas_comun     = $vals[0].Key
            otros_valores       = (($vals | Select-Object -Skip 1 -First 5 | ForEach-Object { $_.Key }) -join ' | ')
        }
    }
    $ruta = ($salida -replace '\.csv$', '') + '-variables.csv'
    $filas | Sort-Object -Property origen, @{ Expression = 'jobs_que_la_tienen'; Descending = $true }, variable | Export-Csv -LiteralPath $ruta -NoTypeInformation -Encoding UTF8
    return $ruta
}

# ============================== principal ==============================
. $Lib
try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }

if ($LogLocal) {
    $texto = Get-Content -LiteralPath $LogLocal -Raw -Encoding UTF8
    foreach ($d in (Extraer $texto $Componentes ([bool]$Todo))) { '{0,-15} {1,-30} {2}' -f $d[0], $d[1], $d[2] }
    return
}
if (-not $Historial) { Write-Host 'Falta el CSV del historial. Ejemplo:  .\Extraer-Logs.ps1 historial.csv -Componentes OPENSHIFT -Probar 5'; return }

# --- API key de RLM: de la variable RLM_TOKEN o preguntada en pantalla. Nunca se escribe en disco. ---
$Token = ''
if ($env:RLM_TOKEN) { $Token = "$($env:RLM_TOKEN)".Trim() }
elseif ($ConToken) {
    $seg = Read-Host -Prompt 'Pega tu API key de RLM (no se muestra)' -AsSecureString
    $Token = (New-Object System.Management.Automation.PSCredential ('x', $seg)).GetNetworkCredential().Password
    if ($Token) { $Token = $Token.Trim() }
    if (-not $Token) { Write-Host 'No se recibio el API key.'; return }
}

# --- Cookie de la sesion del navegador: de la variable RLM_COOKIE o preguntada en pantalla. Nunca se escribe en disco. ---
$Cookie = ''
if ($env:RLM_COOKIE) { $Cookie = "$($env:RLM_COOKIE)".Trim() }
elseif ($ConCookie) {
    $seg = Read-Host -Prompt 'Pega el valor de Cookie de tu sesion de RLM (no se muestra)' -AsSecureString
    $Cookie = (New-Object System.Management.Automation.PSCredential ('x', $seg)).GetNetworkCredential().Password
    if ($Cookie) { $Cookie = ($Cookie -replace '^\s*Cookie\s*:\s*', '').Trim() }
    if (-not $Cookie) { Write-Host 'No se recibio la cookie.'; return }
}

# --- 1. leer el historial y elegir un log por job + ambiente + paso ---
$primera = Get-Content -LiteralPath $Historial -TotalCount 1 -Encoding UTF8
$delim = ','; $mejor = -1
foreach ($c in @(',', ';', "`t", '|')) { $k = ($primera.Split($c)).Count; if ($k -gt $mejor) { $mejor = $k; $delim = $c } }
$COLS = @{
    request_id       = '^(request_?id|id_?request|req_?id)$'
    component        = '^(component(_?name)?|componente)$'
    environment      = '^(environment(_?name)?|env(_?name)?|ambiente)$'
    step_name        = '^(step_?name|step|paso)$'
    application_name = '^(application(_?name)?|app(_?name)?|aplicacion)$'
    request_name     = '^request_?name$'
    step_status      = '^step_?(status|state)$'
    rblogs           = '^(rb_?logs?|logs?|log_?url)$'
}
$soloJobs = $null
if ($Jobs) { $soloJobs = @{}; Get-Content -LiteralPath $Jobs -Encoding UTF8 | ForEach-Object { $t = "$_".Trim().ToLower(); if ($t) { $soloJobs[$t] = 1 } } }

# Cache de la lista de logs elegidos: evita releer todo el historial en cada corrida.
# Solo guarda job, componente, aplicacion, ambiente, paso, request y el enlace del log. Sin credenciales.
$rutaCache = ($Salida -replace '\.csv$', '') + '.elegidos.csv'
$rutaClave = ($Salida -replace '\.csv$', '') + '.elegidos.clave.txt'
$fh = Get-Item -LiteralPath $Historial
$clave = @($fh.FullName, $fh.Length, $fh.LastWriteTimeUtc.Ticks, $Pasos, $Componentes) -join '|'
if ($Jobs) { $fj = Get-Item -LiteralPath $Jobs; $clave += '|' + $fj.Length + '|' + $fj.LastWriteTimeUtc.Ticks }
$items = $null; $leidas = 0
if (-not $SinCache -and (Test-Path -LiteralPath $rutaCache) -and (Test-Path -LiteralPath $rutaClave)) {
    if (("$(Get-Content -LiteralPath $rutaClave -TotalCount 1 -Encoding UTF8)").Trim() -eq $clave) {
        $items = @(Import-Csv -LiteralPath $rutaCache -Encoding UTF8 | ForEach-Object {
                @{ job = $_.job; componente = $_.componente; aplicacion = $_.aplicacion; ambiente = $_.ambiente; paso = $_.paso; request_id = $_.request_id; url = $_.url } })
        Write-Host ("Lista de logs tomada de la corrida anterior ({0}). Para rearmarla usa -SinCache." -f $rutaCache)
    }
}
if ($null -eq $items) {
Write-Host 'Leyendo el historial (con archivos grandes puede tardar unos minutos)...'
$map = $null; $best = @{}; $leidas = 0
Import-Csv -LiteralPath $Historial -Delimiter $delim -Encoding UTF8 | ForEach-Object {
    $row = $_
    if ($null -eq $map) {
        $map = @{}
        foreach ($nombre in $row.PSObject.Properties.Name) {
            $nk = (($nombre -replace [char]0xFEFF, '').Trim().ToLower() -replace '[^a-z0-9]+', '_').Trim('_')
            foreach ($c in $COLS.Keys) { if (-not $map.ContainsKey($c) -and $nk -match $COLS[$c]) { $map[$c] = $nombre } }
        }
        $faltan = @('rblogs', 'request_name', 'environment', 'step_name') | Where-Object { -not $map.ContainsKey($_) }
        if ($faltan) { throw ('El CSV no trae estas columnas: ' + ($faltan -join ', ')) }
    }
    $leidas++
    $url = "$($row.($map.rblogs))".Trim()
    if ($url -match '^https?://') {
        $reqName = "$($row.($map.request_name))"
        if ($reqName -match '^\s*([A-Za-z]\w*?)-(\d{4,7})\.(.+?)-(\d+)(?=\s|$)') {
            $job = $Matches[2] + '.' + $Matches[3]
            $paso = "$($row.($map.step_name))".Trim()
            $comp = ''; if ($map.ContainsKey('component')) { $comp = "$($row.($map.component))".Trim() }
            $pasa = $true
            if ($soloJobs -and -not $soloJobs.ContainsKey($job.ToLower())) { $pasa = $false }
            if ($pasa -and $Pasos -and $paso -notmatch $Pasos) { $pasa = $false }
            if ($pasa -and $Componentes -and $comp -notmatch $Componentes) { $pasa = $false }
            if ($pasa) {
                $amb = "$($row.($map.environment))".Trim()
                $estado = ''; if ($map.ContainsKey('step_status')) { $estado = "$($row.($map.step_status))".Trim().ToLower() }
                $bien = 0; if (@('complete', 'completed', 'success', 'done') -contains $estado) { $bien = 1 }
                $rid = ''; if ($map.ContainsKey('request_id')) { $rid = "$($row.($map.request_id))".Trim() }
                $ridN = 0; $dig = $rid -replace '\D', ''; if ($dig) { try { $ridN = [long]$dig } catch { } }
                $app = ''; if ($map.ContainsKey('application_name')) { $app = "$($row.($map.application_name))".Trim() }
                $key = $job.ToLower() + [char]1 + $amb.ToUpper() + [char]1 + $paso
                $prev = $best[$key]
                if (-not $prev -or $bien -gt $prev.bien -or ($bien -eq $prev.bien -and $ridN -gt $prev.ridN)) {
                    $best[$key] = @{ bien = $bien; ridN = $ridN; item = @{ job = $job; componente = $comp; aplicacion = $app; ambiente = $amb; paso = $paso; request_id = $rid; url = $url } }
                }
            }
        }
    }
}
$items = @($best.Values | ForEach-Object { $_.item })
    $items | ForEach-Object { [pscustomobject]@{ job = $_.job; componente = $_.componente; aplicacion = $_.aplicacion; ambiente = $_.ambiente; paso = $_.paso; request_id = $_.request_id; url = $_.url } } |
        Export-Csv -LiteralPath $rutaCache -NoTypeInformation -Encoding UTF8
    Set-Content -LiteralPath $rutaClave -Encoding UTF8 -Value $clave
}

$rutaHechos = ($Salida -replace '\.csv$', '') + '.hechos.txt'
$hechos = @{}
if ((Test-Path -LiteralPath $rutaHechos) -and -not $Probar) { Get-Content -LiteralPath $rutaHechos -Encoding UTF8 | ForEach-Object { $hechos["$_".Trim()] = 1 } }
$pend = @($items | Where-Object { -not $hechos.ContainsKey($_.url) })
if ($Probar) { $pend = @($pend | Select-Object -First $Probar) }
Write-Host ("Logs elegidos: {1} (uno por job + ambiente + paso). Ya hechos: {2}. Por hacer ahora: {3}." -f $leidas, $items.Count, ($items.Count - @($items | Where-Object { -not $hechos.ContainsKey($_.url) }).Count), $pend.Count)
if (-not $pend.Count) { return }

# --- 2. prueba: pocos logs, a pantalla, sin escribir nada ---
if ($Probar) {
    $errores = @{}
    & $Trabajo $pend '' '' $TimeoutSeg $Reintentos $true $Token $Cookie ([bool]$Todo) | ForEach-Object {
        if ($_ -like '#ERR *') { $e = $_.Substring(5); if ($errores.ContainsKey($e)) { $errores[$e]++ } else { $errores[$e] = 1 } }
        elseif ($_ -like '#FIN *') { $p = $_ -split ' '; Write-Host ("`nBien {0} - con error {1}" -f $p[1], $p[2]) }
        elseif ($_ -notlike '#*') { Write-Host $_ }
    }
    if ($errores.Keys | Where-Object { $_ -match '401|403|login' }) { if ($Cookie) { Write-Host "`nRLM no acepto la cookie, o la sesion vencio. Copia una cookie nueva del navegador y vuelve a lanzar: sigue donde iba." } elseif ($Token) { Write-Host "`nRLM no acepto el API key para bajar logs. Vuelve a lanzar con -ConCookie para usar la sesion del navegador." } else { Write-Host "`nEl servidor pide sesion. Vuelve a lanzar con -ConCookie para usar la sesion del navegador." } }
    return
}

# --- 3. corrida completa: varios grupos a la vez, cada uno escribe su parte ---
if (-not (Test-Path -LiteralPath $Salida)) {
    Set-Content -LiteralPath $Salida -Encoding UTF8 -Value (LineaCsv @('job', 'componente', 'aplicacion', 'ambiente', 'paso', 'request_id', 'origen', 'dato', 'valor'))
}
$nH = [Math]::Max(1, [Math]::Min($Hilos, $pend.Count))
$grupos = @(); for ($i = 0; $i -lt $nH; $i++) { $grupos += , @() }
for ($i = 0; $i -lt $pend.Count; $i++) { $grupos[$i % $nH] += , $pend[$i] }
$dir = (Get-Location).Path
$baseSalida = Join-Path $dir (Split-Path -Leaf $Salida)
$t0 = Get-Date
$trabajos = @()
for ($i = 0; $i -lt $nH; $i++) {
    $pc = "$baseSalida.parte$i"; $ph = "$baseSalida.parte$i.hechos"
    $trabajos += Start-Job -ScriptBlock $Trabajo -ArgumentList @($grupos[$i], $pc, $ph, $TimeoutSeg, $Reintentos, $false, $Token, $Cookie, ([bool]$Todo), $Lib.ToString())
}
$avance = @{}; $errores = @{}
while ($true) {
    $vivos = @($trabajos | Where-Object { $_.State -eq 'Running' })
    foreach ($j in $trabajos) {
        foreach ($l in @(Receive-Job -Job $j)) {
            if ($l -like '#ERR *') { $e = $l.Substring(5); if ($errores.ContainsKey($e)) { $errores[$e]++ } else { $errores[$e] = 1 } }
            elseif ($l -like '#AVANCE *' -or $l -like '#FIN *') { $p = $l -split ' '; if ($l -like '#AVANCE *') { $avance[$j.Id] = @([int]$p[1], [int]$p[2], [int]$p[3]) } }
        }
    }
    $n = 0; $ok = 0; $er = 0; foreach ($a in $avance.Values) { $n += $a[0]; $ok += $a[1]; $er += $a[2] }
    Write-Host ("{0}/{1} - bien {2} - con error {3} - {4:n0} s" -f $n, $pend.Count, $ok, $er, ((Get-Date) - $t0).TotalSeconds)
    if (-not $vivos.Count) { break }
    Start-Sleep -Seconds 5
}
$caidos = @($trabajos | Where-Object { $_.State -eq 'Failed' })
if ($caidos.Count) { Write-Host ("`nNo arrancaron {0} de {1} procesos en segundo plano: {2}" -f $caidos.Count, $nH, $caidos[0].ChildJobs[0].JobStateInfo.Reason.Message) }
$trabajos | Remove-Job -Force

# --- 4. juntar las partes ---
for ($i = 0; $i -lt $nH; $i++) {
    $pc = "$baseSalida.parte$i"; $ph = "$baseSalida.parte$i.hechos"
    if (Test-Path -LiteralPath $pc) { Get-Content -LiteralPath $pc -Encoding UTF8 | Add-Content -LiteralPath $Salida -Encoding UTF8; Remove-Item -LiteralPath $pc }
    if (Test-Path -LiteralPath $ph) { Get-Content -LiteralPath $ph -Encoding UTF8 | Add-Content -LiteralPath $rutaHechos -Encoding UTF8; Remove-Item -LiteralPath $ph }
}
if ($errores.Count) {
    Write-Host "`nErrores:"
    $errores.GetEnumerator() | Sort-Object -Property Value -Descending | Select-Object -First 8 | ForEach-Object { Write-Host ("  {0,5}  {1}" -f $_.Value, $_.Key) }
    if ($errores.Keys | Where-Object { $_ -match '401|403|login' }) { if ($Cookie) { Write-Host "`nRLM no acepto la cookie, o la sesion vencio. Copia una cookie nueva del navegador y vuelve a lanzar: sigue donde iba." } elseif ($Token) { Write-Host "`nRLM no acepto el API key para bajar logs. Vuelve a lanzar con -ConCookie para usar la sesion del navegador." } else { Write-Host "`nEl servidor pide sesion. Vuelve a lanzar con -ConCookie para usar la sesion del navegador." } }
}
Write-Host ("`nDetalle en: " + $Salida)
Write-Host ("Variables (que es comun y que es de cada app) en: " + (Resumir $Salida))
