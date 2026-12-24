# Test-PowerState v0.1

Shows which computers named *g (or any list) are powered ON or OFF right now. Read-only: it only pings and tries to connect. About 15 seconds for 55 PCs. Needs PowerShell 7.

    Test-PowerState.cmd                              every enabled AD computer named *g
    Test-PowerState.cmd -Computer PS01G,RAD11G
    Test-PowerState.cmd -ComputerList MyList.txt
    Test-PowerState.cmd -WatchMinutes 30             keep checking each minute; print only the PCs that change
    Test-PowerState.cmd -DhcpServer <server>         also read DHCP leases (needs the DhcpServer module from RSAT)

States: ON (answers on 5985), ON_NO_WINRM (answers ping or 445 only), OFF (has an address, nothing answers), NO_DNS (no address found anywhere).

NO_DNS can mean "on, but its DNS record is missing" or "off so long that DNS scavenging removed it". The last-logon column (from AD's lastLogonTimestamp, updated about every 14 days) helps tell which. With -DhcpServer, a PC that holds a DHCP lease is found even without a DNS record.

An address that DNS still holds for a PC that has been replaced can answer for a different machine. The tool does not check identity.

Output: a .log and a .csv in the Logs folder beside the script. Exit code 0 when every PC is on, 1 when at least one is not.
Not run before delivery; send back the log if anything misbehaves.
