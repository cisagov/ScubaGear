[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', 'ModuleList')]
$ModuleList = @(
    @{
        ModuleName = 'powershell-yaml'
        ModuleVersion = [version] '0.4.2'
        MaximumVersion = [version] '0.4.12'
        Purpose = 'YAML file processing and configuration management'
        IsPinned = "False"
    }
)

# Pinned MSAL (Microsoft.Identity.Client) dependency closure. These signed assemblies are not
# bundled in the repo; they are downloaded on demand from NuGet into
# ~/.scubagear/MSAL/<Version>/net462 and verified against the hashes and signer below.
# The Update-Msal workflow rewrites this block when a new version is approved.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', 'MsalDependency')]
$MsalDependency = @{
    Version = '4.94.0'
    # Subject substring every bundled assembly's Authenticode signer must contain.
    SignerOrganization = 'O=Microsoft Corporation'
    # Full net462 dependency closure. LibPath is the entry inside the .nupkg; TargetDll is the
    # file name written to the cache; Purpose documents why each assembly is present. Everything
    # after Microsoft.IdentityModel.Abstractions is pulled in transitively (mostly by System.Text.Json).
    Packages = @(
        @{ Id = 'System.Runtime.CompilerServices.Unsafe'; Version = '6.1.2'; Sha256 = '5F6A7F53AF3465F92BEB6DA873EBE0E496206C313313B98BADEE4355A6B25937'; LibPath = 'lib/net462/System.Runtime.CompilerServices.Unsafe.dll'; TargetDll = 'System.Runtime.CompilerServices.Unsafe.dll'; Purpose = '.NET Framework low-level memory shim required by System.Text.Json' }
        @{ Id = 'System.Threading.Tasks.Extensions'; Version = '4.5.4'; Sha256 = 'A304A963CC0796C5179F9C6B7D8022BBCE3B2FA7C029EB6196F631F7B462D678'; LibPath = 'lib/net461/System.Threading.Tasks.Extensions.dll'; TargetDll = 'System.Threading.Tasks.Extensions.dll'; Purpose = 'ValueTask support shim for System.Text.Json' }
        @{ Id = 'Microsoft.Bcl.AsyncInterfaces'; Version = '6.0.0'; Sha256 = 'E3DF87FE2170A7E01F0880AF59CAA8F6EB380B3C40A4F282DFB43912AAF0F895'; LibPath = 'lib/net461/Microsoft.Bcl.AsyncInterfaces.dll'; TargetDll = 'Microsoft.Bcl.AsyncInterfaces.dll'; Purpose = 'IAsyncEnumerable support shim for System.Text.Json' }
        @{ Id = 'System.Buffers'; Version = '4.6.1'; Sha256 = 'B00451E91D016FBEC091AD1E361F3A7015E1D91D4047F7E48A74455B2A673D79'; LibPath = 'lib/net462/System.Buffers.dll'; TargetDll = 'System.Buffers.dll'; Purpose = 'Buffer pooling shim used by System.Memory/System.Text.Json' }
        @{ Id = 'System.Numerics.Vectors'; Version = '4.6.1'; Sha256 = '2BC500A86DCB02F2032D6D877F9E2D6E9E4A79080E57239B4198679D4031F2C7'; LibPath = 'lib/net462/System.Numerics.Vectors.dll'; TargetDll = 'System.Numerics.Vectors.dll'; Purpose = 'SIMD/vector shim used by System.Memory' }
        @{ Id = 'System.Memory'; Version = '4.6.3'; Sha256 = '26078AEB758C9AE985E8BF851F973026061DA6A5EB4837204D0C2D2204C72955'; LibPath = 'lib/net462/System.Memory.dll'; TargetDll = 'System.Memory.dll'; Purpose = 'Span/Memory shim required by System.Text.Json on .NET Framework' }
        @{ Id = 'System.Text.Encodings.Web'; Version = '6.0.0'; Sha256 = '51E9831C61684081BB39B430465BA155FE8082D42291F1C4A0F2C2EA06C5C91A'; LibPath = 'lib/net461/System.Text.Encodings.Web.dll'; TargetDll = 'System.Text.Encodings.Web.dll'; Purpose = 'Safe text encoding used by System.Text.Json' }
        @{ Id = 'System.ValueTuple'; Version = '4.6.2'; Sha256 = '76FD0E366A2B90655FD15D557B0B79504197748358CB578FE3193F6D97BDD9AA'; LibPath = 'lib/net462/System.ValueTuple.dll'; TargetDll = 'System.ValueTuple.dll'; Purpose = '.NET Framework tuple support shim' }
        @{ Id = 'System.Text.Json'; Version = '6.0.10'; Sha256 = '5228D88747711631629CC3D24C9A1BF7AA1A464366F96B1AFBB15F83A9919EC7'; LibPath = 'lib/net461/System.Text.Json.dll'; TargetDll = 'System.Text.Json.dll'; Purpose = 'JSON (de)serialization of token responses on .NET Framework' }
        @{ Id = 'System.Formats.Asn1'; Version = '10.0.16'; Sha256 = '6C9C12AE014F2B539A505EBB98D9C4C8D026E3D9C70DF5D62A5591CDBBBBD7F2'; LibPath = 'lib/net462/System.Formats.Asn1.dll'; TargetDll = 'System.Formats.Asn1.dll'; Purpose = 'ASN.1 parsing for certificate-based authentication' }
        @{ Id = 'Microsoft.IdentityModel.Abstractions'; Version = '8.14.0'; Sha256 = '6E40AECF55A3E7A37E2C758BBC728B702B4846A04AFB7939BC3DAA7C1EF15CA9'; LibPath = 'lib/net462/Microsoft.IdentityModel.Abstractions.dll'; TargetDll = 'Microsoft.IdentityModel.Abstractions.dll'; Purpose = 'Logging/telemetry abstraction (direct MSAL dependency)' }
        @{ Id = 'Microsoft.Bcl.Cryptography'; Version = '10.0.16'; Sha256 = '9402875F0EB9FB8C4A314B33F69E4046DD471FB163A6869A5948E5F9AC11D97B'; LibPath = 'lib/net462/Microsoft.Bcl.Cryptography.dll'; TargetDll = 'Microsoft.Bcl.Cryptography.dll'; Purpose = 'Transitive dependency of the MSAL net462 closure' }
        @{ Id = 'System.Diagnostics.DiagnosticSource'; Version = '6.0.1'; Sha256 = '5E2F30AD48D5962A33FFF4CF423147A9C57F406853AA74DF51C96DB0D95C089E'; LibPath = 'lib/net461/System.Diagnostics.DiagnosticSource.dll'; TargetDll = 'System.Diagnostics.DiagnosticSource.dll'; Purpose = 'MSAL diagnostics/telemetry' }
        @{ Id = 'Microsoft.Identity.Client'; Version = '4.94.0'; Sha256 = '9A7848D0805A6C15F80A3D75F0E6B0B8684380B577067374519FF520D7506E75'; LibPath = 'lib/net462/Microsoft.Identity.Client.dll'; TargetDll = 'Microsoft.Identity.Client.dll'; Purpose = 'MSAL: acquires OAuth tokens for Microsoft Graph and M365 admin APIs' }
    )
    # Expected identity of each extracted assembly (SHA-256 + managed assembly version).
    Files = @(
        @{ File = 'System.Runtime.CompilerServices.Unsafe.dll'; Sha256 = '08CBD7278B66F1E68425A82D4B97181A4130D93E3DD91831407ABA7212CCDACF'; AssemblyVersion = '6.0.3.0' }
        @{ File = 'System.Threading.Tasks.Extensions.dll'; Sha256 = '4F81FFD0DC7204DB75AFC35EA4291769B07C440592F28894260EEA76626A23C6'; AssemblyVersion = '4.2.0.1' }
        @{ File = 'Microsoft.Bcl.AsyncInterfaces.dll'; Sha256 = '295AF2142D9214F3FD84EAFE4778DCA119BE7E0229F14B6BA8D5269C2F1E2E78'; AssemblyVersion = '6.0.0.0' }
        @{ File = 'System.Buffers.dll'; Sha256 = '2D78D770C9CB997199154AE8C018B9F1D1EFBC86729F7264DDE6DBAD2A12CAC3'; AssemblyVersion = '4.0.5.0' }
        @{ File = 'System.Numerics.Vectors.dll'; Sha256 = '20C2FA81B8C70D651099D762954F285FD4F942E63B2D7217C145DAB8D4B2F4C9'; AssemblyVersion = '4.1.6.0' }
        @{ File = 'System.Memory.dll'; Sha256 = 'D5E8E4866F9CFA66F7765660F84B210198893E55335487AFE5EBDA342C0E913D'; AssemblyVersion = '4.0.5.0' }
        @{ File = 'System.Text.Encodings.Web.dll'; Sha256 = '78EB5B4FEE580E163D1BEA1FDB7D371FDFCFD30ACD8708FF62C4372AAA219F7C'; AssemblyVersion = '6.0.0.0' }
        @{ File = 'System.ValueTuple.dll'; Sha256 = '400E432AF60A6A2B3EEDEC5908BE7E7AE0D063ECF0052595F7CD6CFFB7E4E98E'; AssemblyVersion = '4.0.5.0' }
        @{ File = 'System.Text.Json.dll'; Sha256 = 'BDE4850D39245F9758D1346BD67AC890EEC25473B7A7171AD6E631A4C5FD4734'; AssemblyVersion = '6.0.0.10' }
        @{ File = 'System.Formats.Asn1.dll'; Sha256 = '01FF0B94E5A3350AF4DD7233570299145FD051E6B537EB97382AA6D416E849EA'; AssemblyVersion = '10.0.0.16' }
        @{ File = 'Microsoft.IdentityModel.Abstractions.dll'; Sha256 = 'BF8339F8ACC1E7FFC4E6447550644050157446C8F5DD270AE4786FDF7F39075D'; AssemblyVersion = '8.14.0.0' }
        @{ File = 'Microsoft.Bcl.Cryptography.dll'; Sha256 = '8F7B9A6C529D0DDE3FC3B344894F22C57302DE320074C1E6CACED56BD399CCE4'; AssemblyVersion = '10.0.0.16' }
        @{ File = 'System.Diagnostics.DiagnosticSource.dll'; Sha256 = '19BA42737C1C0500373736968F3D15CB7897CB195049FD5F492E6FE1629DAAAB'; AssemblyVersion = '6.0.0.1' }
        @{ File = 'Microsoft.Identity.Client.dll'; Sha256 = '72F932DB90742194E8CF3BA5E011422877CFA2942F15DEF294F7F2301B70CF7D'; AssemblyVersion = '4.94.0.0' }
    )
    # Assemblies must be loaded dependency-first (Windows PowerShell only; PowerShell 7 provides System.*).
    LoadOrder = @(
        'System.Runtime.CompilerServices.Unsafe.dll'
        'System.Threading.Tasks.Extensions.dll'
        'Microsoft.Bcl.AsyncInterfaces.dll'
        'System.Buffers.dll'
        'System.Numerics.Vectors.dll'
        'System.Memory.dll'
        'System.Text.Encodings.Web.dll'
        'System.ValueTuple.dll'
        'System.Text.Json.dll'
        'System.Formats.Asn1.dll'
        'Microsoft.IdentityModel.Abstractions.dll'
        'Microsoft.Bcl.Cryptography.dll'
        'System.Diagnostics.DiagnosticSource.dll'
        'Microsoft.Identity.Client.dll'
    )
}


