namespace Lecorrr.Lab;

using System.Environment;
using System.Environment.Configuration;

/// <summary>
/// The licence of the demo company takes dates from November to February only. People start with the last day of the
/// demo company, but a web service starts with today, and from March to October it could not create a single order.
/// </summary>
codeunit 50122 "Lab Work Date"
{
    Access = Internal;

    [EventSubscriber(ObjectType::Codeunit, Codeunit::"System Initialization", OnAfterLogin, '', false, false)]
    local procedure StartWithTheDayOfTheDemoCompany()
    var
        LogInManagement: Codeunit LogInManagement;
    begin
        if Session.CurrentClientType() in [ClientType::Api, ClientType::ODataV4] then
            WorkDate := LogInManagement.GetDefaultWorkDate();
    end;
}
