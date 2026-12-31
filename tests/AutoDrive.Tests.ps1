# Pester 5, on Windows: Invoke-Pester .\tests
BeforeAll { . "$PSScriptRoot\..\src\common.ps1" }

Describe 'ConvertTo-Selection' {
    It 'parses and de-duplicates' { (ConvertTo-Selection '1, 2,2,4' 6) -join ',' | Should -Be '1,2,4' }
    It 'rejects bad input' {
        foreach ($bad in '0', '7', 'a', '1,,2', '') { ConvertTo-Selection $bad 6 | Should -BeNullOrEmpty }
    }
}

Describe 'Test-PathInside' {
    It 'detects nesting' { Test-PathInside 'C:\a\b' 'C:\A' | Should -BeTrue }
    It 'ignores look-alike prefixes' { Test-PathInside 'C:\ab' 'C:\a' | Should -BeFalse }
}

Describe 'Copy behaviour' {
    BeforeEach {
        $src = Join-Path $TestDrive ([guid]::NewGuid()); $dst = "$src-out"
        New-Item -ItemType Directory "$src\node_modules", "$src\sub dir" -Force | Out-Null
        Set-Content "$src\node_modules\x.js" 'x'
        Set-Content "$src\sub dir\a.txt" 'new'
    }
    It 'writes nothing in list-only mode' {
        Invoke-Robocopy $src $dst "$dst.log" -ListOnly | Should -BeLessThan 8
        Test-Path $dst | Should -BeFalse
    }
    It 'copies and skips excluded folders' {
        Invoke-Robocopy $src $dst "$dst.log" -ExcludeDir 'node_modules' | Should -BeLessThan 8
        Test-Path "$dst\sub dir\a.txt" | Should -BeTrue
        Test-Path "$dst\node_modules" | Should -BeFalse
    }
    It 'never overwrites when asked not to' {
        New-Item -ItemType Directory "$dst\sub dir" -Force | Out-Null
        Set-Content "$dst\sub dir\a.txt" 'keep me'
        Invoke-Robocopy $src $dst "$dst.log" -NeverOverwrite | Out-Null
        Get-Content "$dst\sub dir\a.txt" | Should -Be 'keep me'
    }
}
