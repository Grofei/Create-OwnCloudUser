<#
.SYNOPSIS
    Erstellt Benutzer in OwnCloud über die OCS API
.DESCRIPTION
    Dieses Skript ermöglicht das Anlegen von Benutzern in OwnCloud 10.15.3
    über die Provisioning API (OCS API)
.PARAMETER OwnCloudUrl
    Die Basis-URL der OwnCloud-Installation (z.B. https://cloud.example.com)
.PARAMETER AdminUser
    Der Administrator-Benutzername
.PARAMETER AdminPassword
    Das Administrator-Passwort
.PARAMETER CsvPath
    Pfad zu einer CSV-Datei mit Benutzerdaten (optional)
.EXAMPLE
    .\Create-OwnCloudUsers.ps1 -OwnCloudUrl "https://cloud.example.com" -AdminUser "admin" -AdminPassword "password"
.EXAMPLE
    .\Create-OwnCloudUsers.ps1 -OwnCloudUrl "https://cloud.example.com" -AdminUser "admin" -AdminPassword "password" -CsvPath "users.csv"
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)]
    [string]$OwnCloudUrl,
    
    [Parameter(Mandatory=$true)]
    [string]$AdminUser,
    
    [Parameter(Mandatory=$true)]
    [string]$AdminPassword,
    
    [Parameter(Mandatory=$false)]
    [string]$CsvPath
)

# Ignoriere SSL-Zertifikatsfehler (nur für Entwicklung/Test)
# Für Produktivumgebungen sollte dies entfernt werden
if (-not ([System.Management.Automation.PSTypeName]'ServerCertificateValidationCallback').Type) {
    $certCallback = @"
    using System;
    using System.Net;
    using System.Net.Security;
    using System.Security.Cryptography.X509Certificates;
    public class ServerCertificateValidationCallback
    {
        public static void Ignore()
        {
            if(ServicePointManager.ServerCertificateValidationCallback == null)
            {
                ServicePointManager.ServerCertificateValidationCallback += 
                    delegate
                    (
                        Object obj, 
                        X509Certificate certificate, 
                        X509Chain chain, 
                        SslPolicyErrors errors
                    )
                    {
                        return true;
                    };
            }
        }
    }
"@
    Add-Type $certCallback
}
[ServerCertificateValidationCallback]::Ignore()

# TLS 1.2 aktivieren
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# Basis-URL für OCS API
$OwnCloudUrl = $OwnCloudUrl.TrimEnd('/')
$ApiBaseUrl = "$OwnCloudUrl/ocs/v1.php/cloud"

# Basic Auth Header erstellen
$base64AuthInfo = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes(("{0}:{1}" -f $AdminUser, $AdminPassword)))
$headers = @{
    Authorization = "Basic $base64AuthInfo"
    "OCS-APIRequest" = "true"
}

function New-OwnCloudUser {
    <#
    .SYNOPSIS
        Erstellt einen neuen Benutzer in OwnCloud
    .PARAMETER Username
        Der Benutzername
    .PARAMETER Password
        Das Passwort für den Benutzer
    .PARAMETER DisplayName
        Der Anzeigename (optional)
    .PARAMETER Email
        Die E-Mail-Adresse (optional)
    .PARAMETER Groups
        Array von Gruppennamen, denen der Benutzer zugeordnet werden soll (optional)
    .PARAMETER Quota
        Speicherplatz-Quota (z.B. "5 GB", "unlimited") (optional)
    #>
    param(
        [Parameter(Mandatory=$true)]
        [string]$Username,
        
        [Parameter(Mandatory=$true)]
        [string]$Password,
        
        [Parameter(Mandatory=$false)]
        [string]$DisplayName,
        
        [Parameter(Mandatory=$false)]
        [string]$Email,
        
        [Parameter(Mandatory=$false)]
        [string[]]$Groups,
        
        [Parameter(Mandatory=$false)]
        [string]$Quota
    )
    
    try {
        # Benutzer erstellen
        $createUrl = "$ApiBaseUrl/users"
        $body = @{
            userid = $Username
            password = $Password
        }
        
        Write-Host "Erstelle Benutzer: $Username..." -ForegroundColor Cyan
        
        $response = Invoke-RestMethod -Uri $createUrl -Method Post -Headers $headers -Body $body -ContentType "application/x-www-form-urlencoded"
        
        if ($response.ocs.meta.statuscode -eq 100) {
            Write-Host "✓ Benutzer '$Username' erfolgreich erstellt" -ForegroundColor Green
            
            # Anzeigename setzen
            if ($DisplayName) {
                Set-OwnCloudUserProperty -Username $Username -Key "displayname" -Value $DisplayName
            }
            
            # E-Mail setzen
            if ($Email) {
                Set-OwnCloudUserProperty -Username $Username -Key "email" -Value $Email
            }
            
            # Zu Gruppen hinzufügen
            if ($Groups) {
                foreach ($group in $Groups) {
                    Add-OwnCloudUserToGroup -Username $Username -GroupName $group
                }
            }
            
            # Quota setzen
            if ($Quota) {
                Set-OwnCloudUserProperty -Username $Username -Key "quota" -Value $Quota
            }
            
            return $true
        }
        else {
            Write-Host "✗ Fehler beim Erstellen von Benutzer '$Username': $($response.ocs.meta.message)" -ForegroundColor Red
            return $false
        }
    }
    catch {
        Write-Host "✗ Fehler beim Erstellen von Benutzer '$Username': $($_.Exception.Message)" -ForegroundColor Red
        return $false
    }
}

function Set-OwnCloudUserProperty {
    param(
        [Parameter(Mandatory=$true)]
        [string]$Username,
        
        [Parameter(Mandatory=$true)]
        [string]$Key,
        
        [Parameter(Mandatory=$true)]
        [string]$Value
    )
    
    try {
        $editUrl = "$ApiBaseUrl/users/$Username"
        $body = @{
            key = $Key
            value = $Value
        }
        
        $response = Invoke-RestMethod -Uri $editUrl -Method Put -Headers $headers -Body $body -ContentType "application/x-www-form-urlencoded"
        
        if ($response.ocs.meta.statuscode -eq 100) {
            Write-Host "  ✓ $Key gesetzt: $Value" -ForegroundColor Green
            return $true
        }
        else {
            Write-Host "  ✗ Fehler beim Setzen von $Key : $($response.ocs.meta.message)" -ForegroundColor Yellow
            return $false
        }
    }
    catch {
        Write-Host "  ✗ Fehler beim Setzen von $Key : $($_.Exception.Message)" -ForegroundColor Yellow
        return $false
    }
}

function Add-OwnCloudUserToGroup {
    param(
        [Parameter(Mandatory=$true)]
        [string]$Username,
        
        [Parameter(Mandatory=$true)]
        [string]$GroupName
    )
    
    try {
        # Prüfen ob Gruppe existiert, sonst erstellen
        $groupsUrl = "$ApiBaseUrl/groups"
        $groupsResponse = Invoke-RestMethod -Uri $groupsUrl -Method Get -Headers $headers
        
        $groupExists = $groupsResponse.ocs.data.groups -contains $GroupName
        
        if (-not $groupExists) {
            Write-Host "  → Erstelle Gruppe '$GroupName'..." -ForegroundColor Yellow
            $createGroupUrl = "$ApiBaseUrl/groups"
            $groupBody = @{ groupid = $GroupName }
            $createResponse = Invoke-RestMethod -Uri $createGroupUrl -Method Post -Headers $headers -Body $groupBody -ContentType "application/x-www-form-urlencoded"
        }
        
        # Benutzer zur Gruppe hinzufügen
        $addToGroupUrl = "$ApiBaseUrl/users/$Username/groups"
        $body = @{ groupid = $GroupName }
        
        $response = Invoke-RestMethod -Uri $addToGroupUrl -Method Post -Headers $headers -Body $body -ContentType "application/x-www-form-urlencoded"
        
        if ($response.ocs.meta.statuscode -eq 100) {
            Write-Host "  ✓ Zur Gruppe '$GroupName' hinzugefügt" -ForegroundColor Green
            return $true
        }
        else {
            Write-Host "  ✗ Fehler beim Hinzufügen zur Gruppe '$GroupName': $($response.ocs.meta.message)" -ForegroundColor Yellow
            return $false
        }
    }
    catch {
        Write-Host "  ✗ Fehler beim Hinzufügen zur Gruppe '$GroupName': $($_.Exception.Message)" -ForegroundColor Yellow
        return $false
    }
}

function Test-OwnCloudConnection {
    try {
        Write-Host "Teste Verbindung zu OwnCloud..." -ForegroundColor Cyan
        $testUrl = "$ApiBaseUrl/users"
        $response = Invoke-RestMethod -Uri $testUrl -Method Get -Headers $headers
        
        if ($response.ocs.meta.statuscode -eq 100) {
            Write-Host "✓ Verbindung erfolgreich!" -ForegroundColor Green
            return $true
        }
        else {
            Write-Host "✗ Verbindung fehlgeschlagen: $($response.ocs.meta.message)" -ForegroundColor Red
            return $false
        }
    }
    catch {
        Write-Host "✗ Verbindung fehlgeschlagen: $($_.Exception.Message)" -ForegroundColor Red
        return $false
    }
}

# Hauptprogramm
Write-Host "`n=== OwnCloud Benutzer-Erstellung ===" -ForegroundColor Cyan
Write-Host "OwnCloud URL: $OwnCloudUrl`n" -ForegroundColor Gray

# Verbindung testen
if (-not (Test-OwnCloudConnection)) {
    Write-Host "`nAbbruch: Verbindung zu OwnCloud konnte nicht hergestellt werden." -ForegroundColor Red
    exit 1
}

Write-Host ""

# Benutzer aus CSV-Datei erstellen
if ($CsvPath) {
    if (Test-Path $CsvPath) {
        Write-Host "Importiere Benutzer aus CSV-Datei: $CsvPath`n" -ForegroundColor Cyan
        
        $users = Import-Csv -Path $CsvPath -Delimiter ";" -Encoding UTF8
        $successCount = 0
        $failCount = 0
        
        foreach ($user in $users) {
            $params = @{
                Username = $user.Username
                Password = $user.Password
            }
            
            if ($user.DisplayName) { $params.DisplayName = $user.DisplayName }
            if ($user.Email) { $params.Email = $user.Email }
            if ($user.Quota) { $params.Quota = $user.Quota }
            if ($user.Groups) { 
                $params.Groups = $user.Groups -split ',' | ForEach-Object { $_.Trim() }
            }
            
            if (New-OwnCloudUser @params) {
                $successCount++
            }
            else {
                $failCount++
            }
            Write-Host ""
        }
        
        Write-Host "=== Zusammenfassung ===" -ForegroundColor Cyan
        Write-Host "Erfolgreich: $successCount" -ForegroundColor Green
        Write-Host "Fehlgeschlagen: $failCount" -ForegroundColor $(if($failCount -gt 0){"Red"}else{"Green"})
    }
    else {
        Write-Host "✗ CSV-Datei nicht gefunden: $CsvPath" -ForegroundColor Red
        exit 1
    }
}
# Interaktive Benutzererstellung
else {
    Write-Host "Interaktiver Modus - Benutzer einzeln anlegen`n" -ForegroundColor Cyan
    
    do {
        $username = Read-Host "Benutzername"
        $password = Read-Host "Passwort" -AsSecureString
        $password = [Runtime.InteropServices.Marshal]::PtrToStringAuto([Runtime.InteropServices.Marshal]::SecureStringToBSTR($password))
        $displayName = Read-Host "Anzeigename (optional)"
        $email = Read-Host "E-Mail (optional)"
        $groupsInput = Read-Host "Gruppen, kommagetrennt (optional)"
        $quota = Read-Host "Quota, z.B. '5 GB' oder 'unlimited' (optional)"
        
        $params = @{
            Username = $username
            Password = $password
        }
        
        if ($displayName) { $params.DisplayName = $displayName }
        if ($email) { $params.Email = $email }
        if ($quota) { $params.Quota = $quota }
        if ($groupsInput) { 
            $params.Groups = $groupsInput -split ',' | ForEach-Object { $_.Trim() }
        }
        
        New-OwnCloudUser @params
        Write-Host ""
        
        $continue = Read-Host "Weiteren Benutzer anlegen? (j/n)"
    } while ($continue -eq "j" -or $continue -eq "J")
}

Write-Host "`nFertig!" -ForegroundColor Green
