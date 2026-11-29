// Finite queries, bounded Table mutations and administrative extensions.
// See README.md for exact lexical, compilation and compatibility boundaries.
grammar TransitExtensions;
options { caseInsensitive = true; }

statement: (historicalStatement | selectStatement | mutationStatement | kvWorkloadCommand | logAppendCommand | logConsumeCommand | logClaimCommand | logSettlementCommand | logOffsetCommand | extensionStatement | transactionStatement | managedCommand | sourceCommand) SEMI? EOF;
// The SQL service binds this exact catalog before compiling the inner query.
historicalStatement: (selectStatement | DESCRIBE identifier | EXPLAIN selectStatement) snapshotClause projectionClause? | SHOW TABLES snapshotClause;
snapshotClause: AS OF SNAPSHOT STRING (IN SCHEMA identifier)?;
projectionClause: PROJECTING TO (CURRENT | SNAPSHOT STRING);
// Native cohosted SQL lowers these forms to the direct managed Table owner.
managedCommand
    : CREATE DATAFLOW qualifiedName INTO qualifiedName AS relationalSelect
    | (AUTHORIZE | ACTIVATE | SUSPEND | RESUME | REFRESH | RETIRE) DATAFLOW qualifiedName
    | SHOW DATAFLOW qualifiedName (REVISION INTEGER)?
    | EXPLAIN CREATE DATAFLOW qualifiedName INTO qualifiedName AS relationalSelect
    ;
// Ingestion declarations are distinct from query adapters. Runtime activation
// requires its own qualified catalog, capture and effect owners.
sourceCommand
    : (AUTHORIZE | ACTIVATE | SUSPEND | RESUME | RETIRE) SOURCE identifier
    | AUTHORIZE SINK identifier AS ROLE authorizationRole
    | (ACTIVATE | SUSPEND | RESUME | RETIRE) SINK identifier
    | DROP (SOURCE | CONNECTION | SINK) identifier RESTRICT?
    | SHOW (SOURCE | CONNECTION | SINK) identifier
    | DESCRIBE (SOURCE | CONNECTION | SINK) identifier
    | EXPLAIN (createSource | createSink)
    ;
// Session controls lower to the Catalog-owned local Table transaction contract.
transactionStatement
    : (BEGIN (WORK | TRANSACTION)? | START TRANSACTION) transactionOptions?
    | COMMIT (WORK | TRANSACTION)?
    | ROLLBACK (WORK | TRANSACTION)? (TO SAVEPOINT? identifier)?
    | SAVEPOINT identifier
    | RELEASE SAVEPOINT? identifier
    ;
transactionOptions
    : ISOLATION LEVEL SERIALIZABLE transactionAccess?
    | transactionAccess (ISOLATION LEVEL SERIALIZABLE)?
    ;
transactionAccess: READ (ONLY | WRITE);

// Dedicated administration compiler. Query-only roots do not execute it.
authorizationStatement: authorizationCommand SEMI? EOF;
authorizationCommand
    : grantStatement | revokeStatement
    | CREATE ROLE identifier (WITH? roleOptions)?
    | ALTER ROLE identifier (RENAME TO identifier | WITH? roleOptions)
    | DROP ROLE identifier
    | CREATE SCHEMA identifier (AUTHORIZATION authorizationRole)?
    | ALTER SCHEMA identifier RENAME TO identifier
    | ALTER (DATABASE identifier | SCHEMA identifier | TABLE identifier (DOT identifier)?) OWNER TO authorizationRole
    | DROP SCHEMA identifier RESTRICT?
    | ALTER DEFAULT PRIVILEGES (FOR ROLE authorizationRole)? IN SCHEMA identifier
        (GRANT privilegeList ON TABLES TO grantee grantOption?
        | REVOKE (GRANT OPTION FOR)? privilegeList ON TABLES FROM grantee revokeBehavior?)
    | SET ROLE identifier
    | RESET ROLE
    ;
roleOptions: roleOption+;
roleOption: LOGIN | NOLOGIN | CREATEROLE | NOCREATEROLE;
// Contextual names include CURRENT_ROLE/CURRENT_USER/SESSION_USER/PUBLIC/NONE;
// the production compiler assigns their role meaning and rejects forbidden uses.
authorizationRole: identifier;
grantee: authorizationRole;
authorizationObject: DATABASE identifier | SCHEMA identifier | TABLE? identifier (DOT identifier)?;
privilegeList: ALL PRIVILEGES? | privilege (COMMA privilege)*;
grantOption: WITH GRANT OPTION;
revokeBehavior: RESTRICT | CASCADE;
membershipOption: (ADMIN | INHERIT | SET) (OPTION | TRUE | FALSE);
// Explicit template entry; execution still requires typed parameter binding.
parameterTemplate: templateSelect SEMI? EOF;
templateSelect
    : SELECT selection FROM identifier sourceAlias? templateWhereClause? templateLimitClause?
    | SELECT aggregateSelection FROM LPAREN
        SELECT projection FROM identifier sourceAlias? templateWhereClause? templateLimitClause?
      RPAREN AS identifier templateLimitClause?
    ;
templateWhereClause: WHERE templatePredicate;
templatePredicate: columnReference (IS cellState | comparison (literal | PARAMETER));
templateLimitClause: LIMIT (INTEGER | PARAMETER);

// Explicit Table relational root; admission/type checks remain with RelationalSql.
// The single-source statement root retains its independent LIMIT/subquery profile.
relationalQuery: EXPLAIN? relationalSelect snapshotClause? SEMI? EOF;
relationalSelect
    : SELECT (STAR | identifier DOT STAR | relationalSelection (COMMA relationalSelection)*) FROM relationalTarget relationalJoin?
      whereClause? (GROUP BY columnReference (COMMA columnReference)*)?
      havingClause? orderByClause? limitClause?
    ;
relationalExpression
    : (columnReference | scalarCall) (AT TIME ZONE STRING)?
    | COUNT LPAREN (STAR | (columnReference | scalarCall) (AT TIME ZONE STRING)?) RPAREN
    | SUM LPAREN (columnReference | scalarCall) (AT TIME ZONE STRING)? RPAREN
    ;
relationalSelection: relationalExpression outputAlias?;
havingClause: HAVING havingDisjunction;
havingDisjunction: havingConjunction (OR havingConjunction)*;
havingConjunction: havingNegation (AND havingNegation)*;
havingNegation: NOT havingNegation | LPAREN havingDisjunction RPAREN | havingAtom;
havingAtom: relationalExpression (IS NOT? NULL_ | comparison (literal | PARAMETER));
orderByClause: ORDER BY relationalOrderItem (COMMA relationalOrderItem)*;
relationalOrderItem: relationalExpression (ASC | DESC)? (NULLS (FIRST | LAST))?;
relationalTarget: (qualifiedName | streamSliceTarget) relationalAlias?;
streamSliceTarget
    : STREAM_SLICE LPAREN qualifiedName COMMA PARTITION INTEGER COMMA streamSliceBound (COMMA streamSliceBound)? RPAREN
    ;
streamSliceBound
    : OFFSET INTEGER (TO INTEGER)?
    | TIMESTAMP FROM TIMESTAMP STRING (TO TIMESTAMP STRING)?
    ;
relationalAlias: AS identifier | relationalImplicitAlias;
// Clause words cannot consume the next join/group token as an implicit alias.
relationalImplicitAlias: legacyIdentifier | STREAMS | QUEUES | BY;
relationalJoin: (INNER | LEFT OUTER?)? JOIN relationalTarget ON columnReference EQ columnReference;

// Boolean predicates and a projection bounded by the declared schema at compile time.
// The one derived-table form spells filter -> limit -> aggregate without
// misinterpreting SQL's outer LIMIT as an aggregate input limit.
selectStatement
    : relationalSelect
    | SELECT aggregateSelection FROM LPAREN
        SELECT projection FROM qualifiedName sourceAlias? whereClause? limitClause?
      RPAREN AS identifier limitClause?
    ;
qualifiedName: identifier (DOT identifier)?;
sourceAlias: AS identifier;
selection: projection | aggregateSelection;
aggregateSelection: (COUNT LPAREN (STAR | columnReference | scalarCall) RPAREN | SUM LPAREN (columnReference | scalarCall) RPAREN) outputAlias?;
projection: STAR | identifier DOT STAR | projectionItem (COMMA projectionItem)*;
projectionItem: (columnReference (AT TIME ZONE STRING)? | scalarCall) outputAlias?;
scalarCall: scalarFunction LPAREN scalarArgument (COMMA scalarArgument)* RPAREN;
scalarArgument: (columnReference | scalarCall) (AT TIME ZONE STRING)? | signedInteger | STRING;
scalarFunction: DECIMAL_ADD | DECIMAL_SUBTRACT | DECIMAL_MULTIPLY | DECIMAL_DIVIDE
    | DECIMAL_RESCALE | RANGE_OVERLAPS | RANGE_CONTAINS | RANGE_ADJACENT | RANGE_COMPARE
    | VECTOR_DISTANCE | TIME_BUCKET | LOCAL_TO_UTC;
outputAlias: AS identifier;
columnReference: identifier (DOT identifier)?;
whereClause: WHERE predicate;
predicate: disjunction;
disjunction: conjunction (OR conjunction)*;
conjunction: negation (AND negation)*;
negation: NOT negation | LPAREN predicate RPAREN | predicateAtom;
predicateAtom: columnReference (IS NOT? cellState | comparison (literal | PARAMETER));
cellState: NULL_ | MISSING | TYPE_ERROR | VALUE | CONFLICT;
comparison: EQ | NE | LT | LE | GT | GE;
literal
    : signedInteger | signedNumber | TRUE | FALSE | NULL_ | MISSING
    | STRING (TYPECAST (BYTEA | UINT64 | FLOAT64))?
    | (X | DATE | TIME | TIMESTAMP | UUID | JSON) STRING
    | (STRUCT | ROW | LIST | ARRAY | MAP | INTERVAL) LPAREN (literal (COMMA literal)*)? RPAREN
    | UNION LPAREN identifier COMMA literal RPAREN
    ;
signedNumber: (PLUS | MINUS)? NUMBER;
signedInteger: (PLUS | MINUS)? INTEGER;
limitClause: LIMIT (INTEGER | PARAMETER);

// All mutations bind to a configured catalog and its current permissions.
// Literal/descriptor parsing conveys neither row validity nor execution rights.
mutationStatement
    : INSERT INTO qualifiedName (LPAREN identifier (COMMA identifier)* RPAREN)?
      VALUES mutationRow (COMMA mutationRow)*
    | UPDATE qualifiedName SET assignment (COMMA assignment)* whereClause?
    | TRUNCATE TABLE qualifiedName
    | DELETE FROM qualifiedName whereClause?
    ;
assignment: columnReference EQ mutationValue;
mutationValue: DEFAULT | literal;
mutationRow: LPAREN mutationValue (COMMA mutationValue)* RPAREN;

// Dedicated typed append compiler, also admitted by ordinary SQL sessions.
logAppendStatement: logAppendCommand SEMI? EOF;
logAppendCommand: (PRODUCE | ENQUEUE) INTO qualifiedName logAppendValues
    (PARTITION logAppendOperand)?
    (PRODUCER ID logAppendOperand EPOCH logAppendOperand SEQUENCE logAppendOperand)?
    (WITH LPAREN VISIBLE_AT EQ logAppendOperand RPAREN)?
    (RETURNING projection)?;
logAppendValues
    : DEFAULT VALUES
    | (LPAREN identifier (COMMA identifier)* RPAREN)? VALUES logAppendRow (COMMA logAppendRow)*
    ;
logAppendRow: LPAREN logAppendValue (COMMA logAppendValue)* RPAREN;
logAppendValue: DEFAULT | logAppendOperand;
logAppendOperand: literal | PARAMETER;

// Grammar covers group/wait preparation; execution validates its narrower profile.
logConsumeStatement: logConsumeCommand SEMI? EOF;
logConsumeCommand: CONSUME projection FROM qualifiedName sourceAlias?
    (GROUP workloadReceiptOperand)? workloadWhereClause? templateLimitClause?
    (WAIT workloadTextOperand)?;
// Native admission validates the supported partition routing and wait profile.
logClaimStatement: logClaimCommand SEMI? EOF;
logClaimCommand: CLAIM projection FROM qualifiedName sourceAlias?
    workloadWhereClause? templateLimitClause? WITH LEASE workloadTextOperand
    (WAIT workloadTextOperand)?;
logSettlementStatement: logSettlementCommand SEMI? EOF;
logSettlementCommand: ACK ON QUEUE qualifiedName RECEIPT workloadReceiptOperand
    | NACK ON QUEUE qualifiedName RECEIPT workloadReceiptOperand (WITH LPAREN VISIBLE_AT EQ workloadTimestampOperand RPAREN)?
    | EXTEND LEASE ON QUEUE qualifiedName RECEIPT workloadReceiptOperand BY workloadTextOperand;
logOffsetStatement: logOffsetCommand SEMI? EOF;
logOffsetCommand: COMMIT OFFSET ON STREAM qualifiedName RECEIPT workloadReceiptOperand;
workloadReceiptOperand: X STRING | PARAMETER | NULL_;
workloadTimestampOperand: TIMESTAMP STRING | PARAMETER | NULL_;
workloadTextOperand: STRING | PARAMETER | NULL_;
workloadWhereClause: WHERE workloadDisjunction;
workloadDisjunction: workloadConjunction (OR workloadConjunction)*;
workloadConjunction: workloadNegation (AND workloadNegation)*;
workloadNegation: NOT workloadNegation | LPAREN workloadDisjunction RPAREN | workloadAtom;
workloadAtom: columnReference (IS NOT? cellState | comparison (literal | PARAMETER));


// ---- Parser rules -----------------------------------------------------

extensionStatement
    : createConnection
    | createSource
    | createSink
    | createTable
    | createView
    | dropView
    | alterTable
    | dropTable
    | createLog
    | alterLog
    | dropLog
    | createDocument
    | alterDocument
    | dropDocument
    | createKv
    | grantStatement
    | revokeStatement
    | showStatement
    | sessionSettingStatement
    | configurationSelect
    | describeStatement
    | explainStatement
    ;

// Dedicated log declarations share logical columns, never Table DML semantics.
createLog: CREATE logKind qualifiedName LPAREN tableElement (COMMA tableElement)* RPAREN
    logPartitioning? (WITH logOptions)?;
alterLog: ALTER logKind qualifiedName (SET logOptions | RENAME TO identifier);
dropLog: DROP logKind qualifiedName;
logKind: STREAM | QUEUE;
logPartitioning: (PARTITION BY HASH LPAREN identifier RPAREN)? PARTITIONS INTEGER;
logOptions: LPAREN logOption (COMMA logOption)* RPAREN;
logOption: identifier EQ literal;

// CREATE CONNECTION kafka_conn TO HTTP (endpoint = 'https://...', token = SECRET('...'));
createConnection
    : CREATE CONNECTION identifier TO connectorKind connectionOptions
    ;

// The destination is an existing retained Stream, never a connector option.
createSource
    : CREATE SOURCE identifier FROM connectorKind CONNECTION identifier
      INTO STREAM identifier WITH sourceOptions
    ;
sourceOptions: LPAREN sourceOption (COMMA sourceOption)* RPAREN;
sourceOption: identifier EQ (STRING | INTEGER);

// Application effect target. Publication never dispatches a request.
createSink
    : CREATE SINK identifier INTO connectorKind CONNECTION identifier WITH sinkOptions
    ;
sinkOptions: LPAREN sinkOption (COMMA sinkOption)* RPAREN;
sinkOption: identifier EQ (STRING | INTEGER | TRUE | FALSE);

connectorKind
    : identifier // e.g. HTTP, GRPC: a docs/handbook/reference/connectors.md connector family name
    ;

connectionOptions
    : LPAREN connectionOption (COMMA connectionOption)* RPAREN
    ;

connectionOption
    : identifier EQ optionValue
    ;

optionValue
    : STRING
    | secretRef
    ;

// docs/handbook/reference/security.md#effects-and-secrets: names a credential binding,
// never carries or echoes the secret value itself.
secretRef
    : SECRET LPAREN STRING RPAREN
    ;

// General typed schemas; constraints, aliases and parameter values are checked
// by the shared compiler. Storage/operator/transport admission remains separate.
createView: CREATE VIEW qualifiedName AS SELECT viewColumn (COMMA viewColumn)* FROM qualifiedName sourceAlias? whereClause?;
viewColumn: columnReference outputAlias?;
dropView: DROP VIEW qualifiedName RESTRICT?;
createTable
    : CREATE TABLE (IF NOT EXISTS)? qualifiedName LPAREN tableElement (COMMA tableElement)* RPAREN nativeBindingClause?
    ;
nativeBindingClause: WITH LPAREN identifier EQ STRING RPAREN;
tableElement: columnDef | PRIMARY KEY LPAREN identifier (COMMA identifier)* RPAREN | tableConstraint;
tableConstraint: (CONSTRAINT identifier)? (checkConstraint | foreignKeyConstraint);
checkConstraint: CHECK LPAREN checkPredicate (AND checkPredicate)* RPAREN (NOT VALID)?;
checkPredicate: columnReference (IS NOT? NULL_ | comparison (literal | columnReference));
foreignKeyConstraint
    : FOREIGN KEY constraintColumns columnReferencesConstraint
    ;
columnReferencesConstraint
    : REFERENCES qualifiedName constraintColumns referentialClause* NOT ENFORCED
    ;
constraintColumns: LPAREN identifier (COMMA identifier)* RPAREN;
referentialClause: ON (DELETE | UPDATE) (RESTRICT | NO ACTION | CASCADE | SET NULL_);
columnDef: columnIdentifier dataType columnConstraint*;
columnConstraint
    : nullability | DEFAULT literal | PRIMARY KEY | COLLATE collation
    | ROUNDING identifier | METRIC identifier
    | TIMEZONE STRING TZDB STRING TZIF X STRING
    | (CONSTRAINT identifier)? (checkConstraint | columnReferencesConstraint)
    ;
collation: UTF8_BINARY | ASCII_CI | EBCDIC_CP037 | EBCDIC_037_PAD | EBCDIC_1047_NOPAD;
nullability: NOT NULL_ | NULL_;

dataType
    : scalarTypeName (LPAREN INTEGER (COMMA INTEGER)? RPAREN)? ((WITH | WITHOUT) TIME ZONE)?
    | (STRUCT | ROW | UNION) LPAREN typeField (COMMA typeField)* RPAREN
    | LIST LPAREN dataType nullability? RPAREN
    | ARRAY LPAREN dataType nullability? COMMA INTEGER RPAREN
    | MAP LPAREN dataType nullability? COMMA dataType nullability? RPAREN
    | (RANGE | MULTIRANGE) LT dataType GT
    | VECTOR LPAREN INTEGER COMMA scalarTypeName RPAREN
    ;
// Unknown scalar names/parameter combinations produce attributed binding errors.
// Quoted type names are not aliases. INT8 retains Transit's eight-bit meaning.
scalarTypeName
    : IDENTIFIER | INT64 | UINT64 | FLOAT64 | BOOL | UTF8 | BINARY | BYTEA
    | DATE | TIME | TIMESTAMP | UUID | JSON | INTERVAL
    | DOUBLE PRECISION? | CHARACTER VARYING
    ;
typeField: identifier dataType nullability? OPTIONAL?;

alterTable
    : ALTER TABLE qualifiedName (
        ADD COLUMN? columnDef
      | ADD tableConstraint
      | DROP CONSTRAINT identifier RESTRICT?
      | VALIDATE CONSTRAINT identifier
      | DROP COLUMN? identifier RESTRICT?
      | RENAME COLUMN? identifier TO identifier
      | RENAME TO identifier
      | ALTER COLUMN? identifier (
          SET DEFAULT literal | DROP DEFAULT
        | SET NOT NULL_ | DROP NOT NULL_
        | (SET DATA)? TYPE dataType
        )
      )
    ;
dropTable: DROP TABLE (IF EXISTS)? qualifiedName RESTRICT?;

// Direct Document collections share column and key syntax with Tables.
createDocument
    : CREATE DOCUMENT (IF NOT EXISTS)? qualifiedName (LPAREN tableElement (COMMA tableElement)* RPAREN)?
      (WITH documentOptions)?
    ;
documentOptions: LPAREN documentOption (COMMA documentOption)* RPAREN;
documentOption: identifier EQ literal;
alterDocument
    : ALTER DOCUMENT qualifiedName (
        ADD COLUMN? columnDef
      | DROP COLUMN? identifier RESTRICT?
      | RENAME COLUMN? identifier TO identifier
      | RENAME TO identifier
      | SET documentOptions
      | ALTER COLUMN? identifier (
          SET DEFAULT literal | DROP DEFAULT
        | SET NOT NULL_ | DROP NOT NULL_
        | (SET DATA)? TYPE dataType
        )
      )
    ;
dropDocument: DROP DOCUMENT (IF EXISTS)? qualifiedName RESTRICT?;

// Dedicated direct KV owner; workload verbs do not lower to Table mutations.
createKv
    : CREATE KV identifier LPAREN dataType RPAREN nativeBindingClause?
    ;
kvWorkloadCommand
    : PUT INTO qualifiedName (KEY kvKey VALUE kvValue | VALUES kvEntry (COMMA kvEntry)*) kvExpectation?
    | GET FROM qualifiedName KEY kvKey
    | DELETE FROM qualifiedName (KEY kvKey | KEYS LPAREN kvKey (COMMA kvKey)* RPAREN)
    ;
kvEntry: LPAREN kvKey COMMA kvValue RPAREN;
kvKey: STRING (TYPECAST BYTEA)? | X STRING | PARAMETER;
kvValue: literal | PARAMETER;
kvExpectation: IF (ABSENT | PRESENT);

// One object/role and one recipient. Privilege applicability, duplicate options,
// PUBLIC delegation and role eligibility are production semantic checks.
grantStatement
    : GRANT privilegeList ON authorizationObject TO grantee grantOption?
    | GRANT identifier TO authorizationRole (WITH membershipOption (COMMA membershipOption)*)?
    ;

revokeStatement
    : REVOKE (GRANT OPTION FOR)? privilegeList ON authorizationObject FROM grantee revokeBehavior?
    | REVOKE ((ADMIN | INHERIT | SET) OPTION FOR)? identifier FROM authorizationRole revokeBehavior?
    ;

privilege
    : CONNECT | USAGE | CREATE | SELECT | INSERT | UPDATE | DELETE
    ;

// ALL and bare STORAGE are contextual identifiers parsed by settingKey;
// execution reserves them for settings listing and node storage inspection.
showStatement
    : SHOW (catalogKind | settingKey | STORAGE FOR identifier | logKind identifier | DOCUMENT qualifiedName)
    ;
settingKey: settingIdentifier (DOT identifier)*;
sessionSettingStatement
    : SET settingKey (EQ | TO) (STRING | INTEGER | DEFAULT)
    | RESET settingKey
    ;
// The shared settings compiler admits only these standalone administration and
// metadata forms. Query-only SELECT roots never dispatch configuration changes.
configurationSelect
    : SELECT TRANSIT_RELOAD_CONF LPAREN RPAREN
    | SELECT projection FROM (TRANSIT_SETTINGS | TRANSIT_CONFIG_RELOADS) LPAREN RPAREN
      whereClause? (ORDER BY identifier (ASC | DESC)?)? limitClause?
    ;

catalogKind
    : TABLES
    | STREAMS
    | QUEUES
    | DOCUMENTS
    | DATABASES
    | SCHEMAS
    | SOURCES
    | SINKS
    | CONNECTIONS
    ;

describeStatement
    : DESCRIBE (logKind? identifier | DOCUMENT qualifiedName)
    ;

explainStatement
    : EXPLAIN selectStatement
    ;

identifier: columnIdentifier | CONSTRAINT | CHECK | FOREIGN | REFERENCES;
columnIdentifier: DOCUMENTS | VIEW | settingIdentifier | STREAMS | QUEUES | SNAPSHOT | CURRENT | PROJECTING | DATAFLOW | REVISION | AUTHORIZE | ACTIVATE | SUSPEND | RESUME | REFRESH | RETIRE;
settingIdentifier: legacyIdentifier | JOIN | INNER | LEFT | OUTER | RIGHT | FULL | CROSS | NATURAL | GROUP | BY | HAVING | ORDER;
legacyIdentifier
    : IDENTIFIER | QUOTED_IDENTIFIER | MISSING | TYPE_ERROR | VALUE | CONFLICT | UINT64 | FLOAT64 | EXPLAIN
    | INSERT | UPDATE | DELETE | SET | VALUES | COUNT | SUM | PUT | GET | KEYS | ABSENT | PRESENT
    | ALTER | DROP | ADD | COLUMN | RENAME | RESTRICT | DEFAULT | PRIMARY | KEY | IF | EXISTS
    | COLLATE | UTF8_BINARY | ASCII_CI | EBCDIC_CP037 | EBCDIC_037_PAD | EBCDIC_1047_NOPAD
    | AT | DECIMAL_ADD | DECIMAL_SUBTRACT | DECIMAL_MULTIPLY | DECIMAL_DIVIDE | DECIMAL_RESCALE | RANGE_OVERLAPS | RANGE_CONTAINS | RANGE_ADJACENT | RANGE_COMPARE | VECTOR_DISTANCE | TIME_BUCKET | LOCAL_TO_UTC
    | RANGE | MULTIRANGE | VECTOR | ROUNDING | METRIC | TIMEZONE | TZDB | TZIF
    | DATA | TYPE | STRUCT | ROW | LIST | ARRAY | MAP | UNION | OPTIONAL | WITHOUT | ZONE
    | X | DATE | TIME | TIMESTAMP | UUID | JSON | INTERVAL | DOUBLE | PRECISION | CHARACTER | VARYING
    | ROLE | LOGIN | NOLOGIN | CREATEROLE | NOCREATEROLE | SCHEMA | DATABASE | AUTHORIZATION
    | OWNER | CURRENT_ROLE | CURRENT_USER | SESSION_USER | PUBLIC | ALL | PRIVILEGES
    | OPTION | ADMIN | INHERIT | CASCADE | NONE | RESET | CONNECT | USAGE | IN
    | BEGIN | START | TRANSACTION | WORK | ISOLATION | LEVEL | SERIALIZABLE | READ | ONLY | WRITE | COMMIT | OFFSET | ROLLBACK | SAVEPOINT | RELEASE
    | TRANSIT_RELOAD_CONF | TRANSIT_SETTINGS | TRANSIT_CONFIG_RELOADS | ASC | DESC | NULLS | FIRST | LAST | SOURCE | STORAGE
    | STREAM | STREAM_SLICE | QUEUE | PARTITION | PARTITIONS | HASH
    | PRODUCE | ENQUEUE | PRODUCER | ID | EPOCH | SEQUENCE | VISIBLE_AT | RETURNING
    | CONSUME | CLAIM | LEASE | WAIT | ACK | NACK | EXTEND | RECEIPT
    | ENFORCED | VALID | VALIDATE | NO | ACTION
    ;

AT: 'AT';
DECIMAL_ADD: 'DECIMAL_ADD';
DECIMAL_SUBTRACT: 'DECIMAL_SUBTRACT';
DECIMAL_MULTIPLY: 'DECIMAL_MULTIPLY';
DECIMAL_DIVIDE: 'DECIMAL_DIVIDE';
DECIMAL_RESCALE: 'DECIMAL_RESCALE';
RANGE_OVERLAPS: 'RANGE_OVERLAPS';
RANGE_CONTAINS: 'RANGE_CONTAINS';
RANGE_ADJACENT: 'RANGE_ADJACENT';
RANGE_COMPARE: 'RANGE_COMPARE';
VECTOR_DISTANCE: 'VECTOR_DISTANCE';
TIME_BUCKET: 'TIME_BUCKET';
LOCAL_TO_UTC: 'LOCAL_TO_UTC';
DATAFLOW: 'DATAFLOW';
REVISION: 'REVISION';
AUTHORIZE: 'AUTHORIZE';
ACTIVATE: 'ACTIVATE';
SUSPEND: 'SUSPEND';
RESUME: 'RESUME';
REFRESH: 'REFRESH';
RETIRE: 'RETIRE';

// ---- Lexer rules --------------------------------------------------------
BEGIN: 'BEGIN';
CONSTRAINT: 'CONSTRAINT';
CHECK: 'CHECK';
FOREIGN: 'FOREIGN';
REFERENCES: 'REFERENCES';
ENFORCED: 'ENFORCED';
VALID: 'VALID';
VALIDATE: 'VALIDATE';
NO: 'NO';
ACTION: 'ACTION';
STREAM: 'STREAM';
STREAM_SLICE: 'STREAM_SLICE';
QUEUE: 'QUEUE';
STREAMS: 'STREAMS';
QUEUES: 'QUEUES';
PARTITION: 'PARTITION';
PARTITIONS: 'PARTITIONS';
HASH: 'HASH';
PRODUCE: 'PRODUCE';
ENQUEUE: 'ENQUEUE';
CONSUME: 'CONSUME';
CLAIM: 'CLAIM';
ACK: 'ACK';
NACK: 'NACK';
EXTEND: 'EXTEND';
RECEIPT: 'RECEIPT';
LEASE: 'LEASE';
WAIT: 'WAIT';
PRODUCER: 'PRODUCER';
ID: 'ID';
EPOCH: 'EPOCH';
SEQUENCE: 'SEQUENCE';
VISIBLE_AT: 'VISIBLE_AT';
RETURNING: 'RETURNING';
START: 'START';
TRANSACTION: 'TRANSACTION';
WORK: 'WORK';
ISOLATION: 'ISOLATION';
LEVEL: 'LEVEL';
SERIALIZABLE: 'SERIALIZABLE';
READ: 'READ';
ONLY: 'ONLY';
WRITE: 'WRITE';
COMMIT: 'COMMIT';
OFFSET: 'OFFSET';
ROLLBACK: 'ROLLBACK';
SAVEPOINT: 'SAVEPOINT';
RELEASE: 'RELEASE';
TRANSIT_RELOAD_CONF: 'TRANSIT_RELOAD_CONF';
TRANSIT_SETTINGS: 'TRANSIT_SETTINGS';
TRANSIT_CONFIG_RELOADS: 'TRANSIT_CONFIG_RELOADS';
DATABASES: 'DATABASES';
SCHEMAS: 'SCHEMAS';
ASC: 'ASC';
DESC: 'DESC';
NULLS: 'NULLS';
FIRST: 'FIRST';
LAST: 'LAST';

ROLE: 'ROLE';
LOGIN: 'LOGIN';
NOLOGIN: 'NOLOGIN';
CREATEROLE: 'CREATEROLE';
NOCREATEROLE: 'NOCREATEROLE';
SCHEMA: 'SCHEMA';
DATABASE: 'DATABASE';
AUTHORIZATION: 'AUTHORIZATION';
OWNER: 'OWNER';
CURRENT_ROLE: 'CURRENT_ROLE';
CURRENT_USER: 'CURRENT_USER';
SESSION_USER: 'SESSION_USER';
PUBLIC: 'PUBLIC';
ALL: 'ALL';
PRIVILEGES: 'PRIVILEGES';
OPTION: 'OPTION';
ADMIN: 'ADMIN';
INHERIT: 'INHERIT';
CASCADE: 'CASCADE';
NONE: 'NONE';
RESET: 'RESET';
CONNECT: 'CONNECT';
USAGE: 'USAGE';
IN: 'IN';

JOIN: 'JOIN';
INNER: 'INNER';
LEFT: 'LEFT';
OUTER: 'OUTER';
RIGHT: 'RIGHT';
FULL: 'FULL';
CROSS: 'CROSS';
NATURAL: 'NATURAL';
GROUP: 'GROUP';
BY: 'BY';
HAVING: 'HAVING';
ORDER: 'ORDER';
SELECT: 'SELECT';
WHERE: 'WHERE';
LIMIT: 'LIMIT';
COUNT: 'COUNT';
SUM: 'SUM';
IS: 'IS';
AND: 'AND';
OR: 'OR';
TRUE: 'TRUE';
FALSE: 'FALSE';
BYTEA: 'BYTEA';
// Contextual keywords remain usable as existing unquoted source/column names.
MISSING: 'MISSING';
TYPE_ERROR: 'TYPE_ERROR';
VALUE: 'VALUE';
CONFLICT: 'CONFLICT';
UINT64: 'UINT64';
FLOAT64: 'FLOAT64';
EXPLAIN: 'EXPLAIN';
ALTER: 'ALTER';
DROP: 'DROP';
ADD: 'ADD';
COLUMN: 'COLUMN';
RENAME: 'RENAME';
RESTRICT: 'RESTRICT';
DEFAULT: 'DEFAULT';
PRIMARY: 'PRIMARY';
COLLATE: 'COLLATE';
RANGE: 'RANGE';
MULTIRANGE: 'MULTIRANGE';
VECTOR: 'VECTOR';
ROUNDING: 'ROUNDING';
METRIC: 'METRIC';
TIMEZONE: 'TIMEZONE';
TZDB: 'TZDB';
TZIF: 'TZIF';
UTF8_BINARY: 'UTF8_BINARY';
ASCII_CI: 'ASCII_CI';
EBCDIC_CP037: 'EBCDIC_CP037';
EBCDIC_037_PAD: 'EBCDIC_037_PAD';
EBCDIC_1047_NOPAD: 'EBCDIC_1047_NOPAD';
KEY: 'KEY';
PUT: 'PUT';
GET: 'GET';
KEYS: 'KEYS';
ABSENT: 'ABSENT';
PRESENT: 'PRESENT';
IF: 'IF';
EXISTS: 'EXISTS';
DATA: 'DATA';
TYPE: 'TYPE';
STRUCT: 'STRUCT';
ROW: 'ROW';
LIST: 'LIST';
ARRAY: 'ARRAY';
MAP: 'MAP';
UNION: 'UNION';
OPTIONAL: 'OPTIONAL';
WITHOUT: 'WITHOUT';
ZONE: 'ZONE';
X: 'X';
DATE: 'DATE';
TIME: 'TIME';
TIMESTAMP: 'TIMESTAMP';
UUID: 'UUID';
JSON: 'JSON';
INTERVAL: 'INTERVAL';
DOUBLE: 'DOUBLE';
PRECISION: 'PRECISION';
CHARACTER: 'CHARACTER';
VARYING: 'VARYING';
INSERT: 'INSERT';
UPDATE: 'UPDATE';
DELETE: 'DELETE';
TRUNCATE: 'TRUNCATE';
SET: 'SET';
VALUES: 'VALUES';
CREATE: 'CREATE';
CONNECTION: 'CONNECTION';
CONNECTIONS: 'CONNECTIONS';
SOURCE: 'SOURCE';
SOURCES: 'SOURCES';
SINK: 'SINK';
SINKS: 'SINKS';
VIEW: 'VIEW';
TABLE: 'TABLE';
TABLES: 'TABLES';
DOCUMENT: 'DOCUMENT';
DOCUMENTS: 'DOCUMENTS';
KV: 'KV';
TO: 'TO';
FROM: 'FROM';
INTO: 'INTO';
WITH: 'WITH';
GRANT: 'GRANT';
REVOKE: 'REVOKE';
ON: 'ON';
SHOW: 'SHOW';
STORAGE: 'STORAGE';
DESCRIBE: 'DESCRIBE';
NOT: 'NOT';
NULL_: 'NULL';
SECRET: 'SECRET';
AS: 'AS';
OF: 'OF';
FOR: 'FOR';
SNAPSHOT: 'SNAPSHOT';
PROJECTING: 'PROJECTING';
CURRENT: 'CURRENT';
INT64: 'INT64';
BOOL: 'BOOL';
UTF8: 'UTF8';
BINARY: 'BINARY';

LPAREN: '(';
RPAREN: ')';
COMMA: ',';
DOT: '.';
STAR: '*';
TYPECAST: '::';
PLUS: '+';
MINUS: '-';
EQ: '=';
NE: '<>' | '!=';
LE: '<=';
LT: '<';
GE: '>=';
GT: '>';
SEMI: ';';

IDENTIFIER: [a-z_][a-z0-9_]*;
QUOTED_IDENTIFIER: '"' ('""' | ~["\u0000])+ '"';
NUMBER: [0-9]+ ('.' [0-9]+ ([e] [+-]? [0-9]+)? | [e] [+-]? [0-9]+);
INTEGER: [0-9]+;
PARAMETER: '$' [0-9]+;
// standard_conforming_strings=on: doubled quotes escape a quote; backslashes
// are literal. E strings, dollar quoting and adjacent string concatenation
// are outside this profile.
STRING: '\'' ('\'\'' | ~['\u0000])* '\'';
LINE_COMMENT: '--' ~[\r\n]* -> skip;
BLOCK_COMMENT: '/*' (BLOCK_COMMENT | .)*? '*/' -> skip;
WS: [ \t\r\n]+ -> skip;
