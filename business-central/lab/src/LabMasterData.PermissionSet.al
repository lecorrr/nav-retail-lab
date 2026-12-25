namespace Lecorrr.Lab;

permissionset 50120 "Lab Master Data"
{
    Caption = 'Lab Master Data';
    Assignable = true;
    Permissions =
        codeunit "Lab Master Data" = X,
        codeunit "Lab Prices" = X,
        codeunit "Lab Inventory Cost" = X;
}
