-- What the server's administration needs inside the company's own database.

-- A restore drill writes one mark just before the moment it restores to and one just after. The copy must have
-- the first and must not have the second.
CREATE TABLE ops.RestoreMark
(
    RestoreMarkId  int           IDENTITY (1, 1) NOT NULL,
    WrittenAt      datetime2(3)  NOT NULL CONSTRAINT DF_RestoreMark_WrittenAt DEFAULT (SYSDATETIME()),
    CONSTRAINT PK_RestoreMark PRIMARY KEY CLUSTERED (RestoreMarkId)
);
GO

CREATE ROLE Operator;
GO
GRANT EXECUTE ON SCHEMA::ops TO Operator;
GO
