if type -q wsl.exe; or string match -qr 'MINGW|MSYS|CYGWIN' (uname -s)
    alias wslview="explorer.exe"
    alias explorer="explorer.exe"
    alias wsl="wsl.exe"
    alias clip="clip.exe"
    alias logout="logoff.exe"
    alias logoff="logoff.exe"
    alias shutdown="powershell.exe Stop-Computer"
    alias reboot="powershell.exe Restart-Computer"
    alias reboot-deep="shutdown.exe /g /t 0"
    alias komorebi="komorebi.exe"
    alias komorebi-restart="komorebic.exe stop; komorebic.exe start"
    alias pwsh="pwsh.exe"
    alias cmd="cmd.exe"
    alias powershell="powershell.exe"
    alias notepad="notepad.exe"
    alias calc="calc.exe"
    alias mspaint="mspaint.exe"
    alias taskmgr="taskmgr.exe"
    alias wt="wt.exe"
    alias winget="winget.exe"
    alias control="control.exe"
    export BROWSER=wslview
    if string match -qr 'MINGW|MSYS|CYGWIN' (uname -s)
        set -gx DISTRO msys2
    else
        set -gx DISTRO wsl
    end

    function killall --description "Kill windows processes"
        /mnt/c/Windows/System32/taskkill.exe /F /IM "$argv[1].exe"
    end

	function dig --description "Run nslookup query via 8.8.8.8"
	    nslookup.exe $argv[1] 8.8.8.8
	end
end

