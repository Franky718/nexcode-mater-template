# =========================================================================
# GESTOR AUXILIAR - INSTALACIÓN Y ACCESO MÓVIL (NEXCODE V4)
# =========================================================================
Clear-Host
Write-Host "=========================================================" -ForegroundColor Green
Write-Host "   NEXCODE V4 - ACCESO Y CONFIGURACIÓN MÓVIL (PWA)       " -ForegroundColor Green
Write-Host "=========================================================" -ForegroundColor Green

# Verificación de contenedores Podman activos
podman ps -a

\172.24.176.1 = "192.168.1.50"
\MSFT_NetAdapter (CreationClassName = "MSFT_NetAdapter", DeviceID = "{DDD66D32-BBBA-4BA2-8626-36BA4221ED52}", SystemCreationClassName = "CIM_NetworkPort", SystemName = "yo") = Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object {\.Status -eq "Up"()} | Select-Object -First 1
if (\MSFT_NetAdapter (CreationClassName = "MSFT_NetAdapter", DeviceID = "{DDD66D32-BBBA-4BA2-8626-36BA4221ED52}", SystemCreationClassName = "CIM_NetworkPort", SystemName = "yo")) {
    \MSFT_NetIPAddress (Name = ";A?8??8;A@8;55?:55;55;", CreationClassName = "", SystemCreationClassName = "", SystemName = "") = Get-NetIPAddress -InterfaceIndex \MSFT_NetAdapter (CreationClassName = "MSFT_NetAdapter", DeviceID = "{DDD66D32-BBBA-4BA2-8626-36BA4221ED52}", SystemCreationClassName = "CIM_NetworkPort", SystemName = "yo").ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue
    if (\MSFT_NetIPAddress (Name = ";A?8??8;A@8;55?:55;55;", CreationClassName = "", SystemCreationClassName = "", SystemName = "")) { \172.24.176.1 = \MSFT_NetIPAddress (Name = ";A?8??8;A@8;55?:55;55;", CreationClassName = "", SystemCreationClassName = "", SystemName = "").IPAddress }
}

Write-Host ""
Write-Host "  -> En tu Laptop (Local):    http://localhost:3000      " -ForegroundColor White
Write-Host "  -> En tu Celular (Wi-Fi):   http://\     " -ForegroundColor White
Write-Host "---------------------------------------------------------" -ForegroundColor Cyan
Write-Host " INSTRUCCIONES DE INSTALACIÓN EN EL CELULAR:" -ForegroundColor Yellow
Write-Host " 1. Conecta tu celular a la misma red Wi-Fi de esta laptop." -ForegroundColor White
Write-Host " 2. Abre Chrome o Safari e ingresa a: http://\" -ForegroundColor White
Write-Host " 3. Toca el menú del navegador y selecciona 'Instalar aplicación'" -ForegroundColor White
Write-Host "    o 'Agregar a la pantalla principal' para tenerla tipo app." -ForegroundColor White
Write-Host "=========================================================" -ForegroundColor Green
Read-Host "Presione Enter para regresar al menú principal"
