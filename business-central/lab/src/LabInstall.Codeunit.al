namespace Lecorrr.Lab;

using System.Integration;

/// <summary>
/// Makes the lab's codeunits callable: POST /ODataV4/LabMasterData_Load and /ODataV4/LabPrices_Calculate.
/// </summary>
codeunit 50121 "Lab Install"
{
    Access = Internal;
    Subtype = Install;

    trigger OnInstallAppPerDatabase()
    var
        TenantWebService: Record "Tenant Web Service";
        WebServiceManagement: Codeunit "Web Service Management";
    begin
        WebServiceManagement.CreateTenantWebService(
            TenantWebService."Object Type"::Codeunit, Codeunit::"Lab Master Data", 'LabMasterData', true);
        WebServiceManagement.CreateTenantWebService(
            TenantWebService."Object Type"::Codeunit, Codeunit::"Lab Prices", 'LabPrices', true);
    end;
}
