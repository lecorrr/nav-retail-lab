-- What the tills of the simulated chain have to send, one file for each till and day. Some files stay in the store at
-- first, as they do when the connection is down.
CREATE TABLE sim.TillPackage
(
    PackageId   int             IDENTITY (1, 1) NOT NULL,
    RegisterNo  bigint          NOT NULL,
    Day         date            NOT NULL,
    LastNo      int             NOT NULL,  -- the number of the last document in it
    IsLate      bit             NOT NULL,
    Content     varbinary(max)  NOT NULL,
    CONSTRAINT PK_TillPackage PRIMARY KEY CLUSTERED (PackageId)
);

CREATE NONCLUSTERED INDEX IX_TillPackage_Day ON sim.TillPackage (Day);
GO
