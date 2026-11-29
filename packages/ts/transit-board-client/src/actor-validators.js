// Generated; no runtime code generation or eval.
import lengthModule from "ajv/dist/runtime/ucs2length.js";
const ucs2length = lengthModule.default ?? lengthModule;
"use strict";
export const ActorRequest = validate3473;
const schema943 = {"type":"object","additionalProperties":false,"properties":{"definition":{"$ref":"#/$defs/ActorRequest/$defs/T1"},"control":{"$ref":"#/$defs/ActorRequest/$defs/T2"},"pid":{"$ref":"#/$defs/ActorRequest/$defs/T7"},"expected":{"$ref":"#/$defs/ActorRequest/$defs/T9"},"inbox_offset":{"$ref":"#/$defs/ActorRequest/$defs/T9"},"outbox_offset":{"$ref":"#/$defs/ActorRequest/$defs/T9"},"journal_group":{"$ref":"#/$defs/ActorRequest/$defs/T9"}},"required":["definition","control","pid","expected","inbox_offset","outbox_offset","journal_group"]};
const schema21 = {"type":"string","enum":["bbc1b2f4662aba1ad7be4b244789eac1b0ab652645f02ff2e67998ada54d0b03"]};

function validate3474(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3474.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(typeof data !== "string"){
validate3474.errors = [{}];
return false;
}
if(!(data === "bbc1b2f4662aba1ad7be4b244789eac1b0ab652645f02ff2e67998ada54d0b03")){
validate3474.errors = [{}];
return false;
}
validate3474.errors = vErrors;
return errors === 0;
}
validate3474.evaluated = {"dynamicProps":false,"dynamicItems":false};

const schema945 = {"oneOf":[{"type":"object","additionalProperties":false,"required":["exact"],"properties":{"exact":{"$ref":"#/$defs/ActorRequest/$defs/T3"}}},{"type":"object","additionalProperties":false,"required":["named"],"properties":{"named":{"$ref":"#/$defs/ActorRequest/$defs/T8"}}}]};
const schema946 = {"type":"object","additionalProperties":false,"properties":{"object":{"$ref":"#/$defs/ActorRequest/$defs/T4"},"revision":{"$ref":"#/$defs/ActorRequest/$defs/T7"},"digest":{"$ref":"#/$defs/ActorRequest/$defs/T7"}},"required":["object","revision","digest"]};
const schema947 = {"type":"object","additionalProperties":false,"properties":{"scope":{"$ref":"#/$defs/ActorRequest/$defs/T5"},"branch":{"$ref":"#/$defs/ActorRequest/$defs/T7"},"object":{"$ref":"#/$defs/ActorRequest/$defs/T7"}},"required":["scope","branch","object"]};
const schema948 = {"type":"object","additionalProperties":false,"properties":{"realm":{"$ref":"#/$defs/ActorRequest/$defs/T6"},"resource":{"$ref":"#/$defs/ActorRequest/$defs/T6"},"catalog":{"$ref":"#/$defs/ActorRequest/$defs/T7"}},"required":["realm","resource","catalog"]};
const schema22 = {"type":"integer","minimum":0,"maximum":9007199254740991};

function validate3480(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3480.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(!(((typeof data == "number") && (!(data % 1) && !isNaN(data))) && (isFinite(data)))){
validate3480.errors = [{}];
return false;
}
if(errors === 0){
if((typeof data == "number") && (isFinite(data))){
if(data > 9007199254740991 || isNaN(data)){
validate3480.errors = [{}];
return false;
}
else {
if(data < 0 || isNaN(data)){
validate3480.errors = [{}];
return false;
}
}
}
}
validate3480.errors = vErrors;
return errors === 0;
}
validate3480.evaluated = {"dynamicProps":false,"dynamicItems":false};

const schema950 = {"type":"string","maxLength":262144};
const func3 = ucs2length;

function validate3483(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3483.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(errors === 0){
if(typeof data === "string"){
if(func3(data) > 262144){
validate3483.errors = [{}];
return false;
}
}
else {
validate3483.errors = [{}];
return false;
}
}
validate3483.errors = vErrors;
return errors === 0;
}
validate3483.evaluated = {"dynamicProps":false,"dynamicItems":false};


function validate3479(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3479.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(errors === 0){
if(data && typeof data == "object" && !Array.isArray(data)){
let missing0;
if((((data.realm === undefined) && (missing0 = "realm")) || ((data.resource === undefined) && (missing0 = "resource"))) || ((data.catalog === undefined) && (missing0 = "catalog"))){
validate3479.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(((key0 === "realm") || (key0 === "resource")) || (key0 === "catalog"))){
validate3479.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.realm !== undefined){
const _errs2 = errors;
if(!(validate3480(data.realm, {instancePath:instancePath+"/realm",parentData:data,parentDataProperty:"realm",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3480.errors : vErrors.concat(validate3480.errors);
errors = vErrors.length;
}
var valid0 = _errs2 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.resource !== undefined){
const _errs3 = errors;
if(!(validate3480(data.resource, {instancePath:instancePath+"/resource",parentData:data,parentDataProperty:"resource",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3480.errors : vErrors.concat(validate3480.errors);
errors = vErrors.length;
}
var valid0 = _errs3 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.catalog !== undefined){
const _errs4 = errors;
if(!(validate3483(data.catalog, {instancePath:instancePath+"/catalog",parentData:data,parentDataProperty:"catalog",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3483.errors : vErrors.concat(validate3483.errors);
errors = vErrors.length;
}
var valid0 = _errs4 === errors;
}
else {
var valid0 = true;
}
}
}
}
}
}
else {
validate3479.errors = [{}];
return false;
}
}
validate3479.errors = vErrors;
return errors === 0;
}
validate3479.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};


function validate3478(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3478.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(errors === 0){
if(data && typeof data == "object" && !Array.isArray(data)){
let missing0;
if((((data.scope === undefined) && (missing0 = "scope")) || ((data.branch === undefined) && (missing0 = "branch"))) || ((data.object === undefined) && (missing0 = "object"))){
validate3478.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(((key0 === "scope") || (key0 === "branch")) || (key0 === "object"))){
validate3478.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.scope !== undefined){
const _errs2 = errors;
if(!(validate3479(data.scope, {instancePath:instancePath+"/scope",parentData:data,parentDataProperty:"scope",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3479.errors : vErrors.concat(validate3479.errors);
errors = vErrors.length;
}
var valid0 = _errs2 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.branch !== undefined){
const _errs3 = errors;
if(!(validate3483(data.branch, {instancePath:instancePath+"/branch",parentData:data,parentDataProperty:"branch",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3483.errors : vErrors.concat(validate3483.errors);
errors = vErrors.length;
}
var valid0 = _errs3 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.object !== undefined){
const _errs4 = errors;
if(!(validate3483(data.object, {instancePath:instancePath+"/object",parentData:data,parentDataProperty:"object",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3483.errors : vErrors.concat(validate3483.errors);
errors = vErrors.length;
}
var valid0 = _errs4 === errors;
}
else {
var valid0 = true;
}
}
}
}
}
}
else {
validate3478.errors = [{}];
return false;
}
}
validate3478.errors = vErrors;
return errors === 0;
}
validate3478.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};


function validate3477(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3477.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(errors === 0){
if(data && typeof data == "object" && !Array.isArray(data)){
let missing0;
if((((data.object === undefined) && (missing0 = "object")) || ((data.revision === undefined) && (missing0 = "revision"))) || ((data.digest === undefined) && (missing0 = "digest"))){
validate3477.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(((key0 === "object") || (key0 === "revision")) || (key0 === "digest"))){
validate3477.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.object !== undefined){
const _errs2 = errors;
if(!(validate3478(data.object, {instancePath:instancePath+"/object",parentData:data,parentDataProperty:"object",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3478.errors : vErrors.concat(validate3478.errors);
errors = vErrors.length;
}
var valid0 = _errs2 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.revision !== undefined){
const _errs3 = errors;
if(!(validate3483(data.revision, {instancePath:instancePath+"/revision",parentData:data,parentDataProperty:"revision",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3483.errors : vErrors.concat(validate3483.errors);
errors = vErrors.length;
}
var valid0 = _errs3 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.digest !== undefined){
const _errs4 = errors;
if(!(validate3483(data.digest, {instancePath:instancePath+"/digest",parentData:data,parentDataProperty:"digest",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3483.errors : vErrors.concat(validate3483.errors);
errors = vErrors.length;
}
var valid0 = _errs4 === errors;
}
else {
var valid0 = true;
}
}
}
}
}
}
else {
validate3477.errors = [{}];
return false;
}
}
validate3477.errors = vErrors;
return errors === 0;
}
validate3477.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};

const schema951 = {"type":"object","additionalProperties":false,"properties":{"namespace":{"$ref":"#/$defs/ActorRequest/$defs/T6"},"name":{"$ref":"#/$defs/ActorRequest/$defs/T7"}},"required":["namespace","name"]};

function validate3492(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3492.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(errors === 0){
if(data && typeof data == "object" && !Array.isArray(data)){
let missing0;
if(((data.namespace === undefined) && (missing0 = "namespace")) || ((data.name === undefined) && (missing0 = "name"))){
validate3492.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!((key0 === "namespace") || (key0 === "name"))){
validate3492.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.namespace !== undefined){
const _errs2 = errors;
if(!(validate3480(data.namespace, {instancePath:instancePath+"/namespace",parentData:data,parentDataProperty:"namespace",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3480.errors : vErrors.concat(validate3480.errors);
errors = vErrors.length;
}
var valid0 = _errs2 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.name !== undefined){
const _errs3 = errors;
if(!(validate3483(data.name, {instancePath:instancePath+"/name",parentData:data,parentDataProperty:"name",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3483.errors : vErrors.concat(validate3483.errors);
errors = vErrors.length;
}
var valid0 = _errs3 === errors;
}
else {
var valid0 = true;
}
}
}
}
}
else {
validate3492.errors = [{}];
return false;
}
}
validate3492.errors = vErrors;
return errors === 0;
}
validate3492.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};


function validate3476(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3476.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
const _errs0 = errors;
let valid0 = false;
let passing0 = null;
const _errs1 = errors;
if(errors === _errs1){
if(data && typeof data == "object" && !Array.isArray(data)){
let missing0;
if((data.exact === undefined) && (missing0 = "exact")){
const err0 = {};
if(vErrors === null){
vErrors = [err0];
}
else {
vErrors.push(err0);
}
errors++;
}
else {
const _errs3 = errors;
for(const key0 in data){
if(!(key0 === "exact")){
const err1 = {};
if(vErrors === null){
vErrors = [err1];
}
else {
vErrors.push(err1);
}
errors++;
break;
}
}
if(_errs3 === errors){
if(data.exact !== undefined){
if(!(validate3477(data.exact, {instancePath:instancePath+"/exact",parentData:data,parentDataProperty:"exact",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3477.errors : vErrors.concat(validate3477.errors);
errors = vErrors.length;
}
}
}
}
}
else {
const err2 = {};
if(vErrors === null){
vErrors = [err2];
}
else {
vErrors.push(err2);
}
errors++;
}
}
var _valid0 = _errs1 === errors;
if(_valid0){
valid0 = true;
passing0 = 0;
var props0 = true;
}
const _errs5 = errors;
if(errors === _errs5){
if(data && typeof data == "object" && !Array.isArray(data)){
let missing1;
if((data.named === undefined) && (missing1 = "named")){
const err3 = {};
if(vErrors === null){
vErrors = [err3];
}
else {
vErrors.push(err3);
}
errors++;
}
else {
const _errs7 = errors;
for(const key1 in data){
if(!(key1 === "named")){
const err4 = {};
if(vErrors === null){
vErrors = [err4];
}
else {
vErrors.push(err4);
}
errors++;
break;
}
}
if(_errs7 === errors){
if(data.named !== undefined){
if(!(validate3492(data.named, {instancePath:instancePath+"/named",parentData:data,parentDataProperty:"named",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3492.errors : vErrors.concat(validate3492.errors);
errors = vErrors.length;
}
}
}
}
}
else {
const err5 = {};
if(vErrors === null){
vErrors = [err5];
}
else {
vErrors.push(err5);
}
errors++;
}
}
var _valid0 = _errs5 === errors;
if(_valid0 && valid0){
valid0 = false;
passing0 = [passing0, 1];
}
else {
if(_valid0){
valid0 = true;
passing0 = 1;
if(props0 !== true){
props0 = true;
}
}
}
if(!valid0){
const err6 = {};
if(vErrors === null){
vErrors = [err6];
}
else {
vErrors.push(err6);
}
errors++;
validate3476.errors = vErrors;
return false;
}
else {
errors = _errs0;
if(vErrors !== null){
if(_errs0){
vErrors.length = _errs0;
}
else {
vErrors = null;
}
}
}
validate3476.errors = vErrors;
evaluated0.props = props0;
return errors === 0;
}
validate3476.evaluated = {"dynamicProps":true,"dynamicItems":false};

const schema952 = {"anyOf":[{"$ref":"#/$defs/ActorRequest/$defs/T7"},{"type":"null"}]};

function validate3498(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3498.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
const _errs0 = errors;
let valid0 = false;
const _errs1 = errors;
if(!(validate3483(data, {instancePath,parentData,parentDataProperty,rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3483.errors : vErrors.concat(validate3483.errors);
errors = vErrors.length;
}
var _valid0 = _errs1 === errors;
valid0 = valid0 || _valid0;
const _errs2 = errors;
if(data !== null){
const err0 = {};
if(vErrors === null){
vErrors = [err0];
}
else {
vErrors.push(err0);
}
errors++;
}
var _valid0 = _errs2 === errors;
valid0 = valid0 || _valid0;
if(!valid0){
const err1 = {};
if(vErrors === null){
vErrors = [err1];
}
else {
vErrors.push(err1);
}
errors++;
validate3498.errors = vErrors;
return false;
}
else {
errors = _errs0;
if(vErrors !== null){
if(_errs0){
vErrors.length = _errs0;
}
else {
vErrors = null;
}
}
}
validate3498.errors = vErrors;
return errors === 0;
}
validate3498.evaluated = {"dynamicProps":false,"dynamicItems":false};


function validate3473(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3473.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(errors === 0){
if(data && typeof data == "object" && !Array.isArray(data)){
let missing0;
if((((((((data.definition === undefined) && (missing0 = "definition")) || ((data.control === undefined) && (missing0 = "control"))) || ((data.pid === undefined) && (missing0 = "pid"))) || ((data.expected === undefined) && (missing0 = "expected"))) || ((data.inbox_offset === undefined) && (missing0 = "inbox_offset"))) || ((data.outbox_offset === undefined) && (missing0 = "outbox_offset"))) || ((data.journal_group === undefined) && (missing0 = "journal_group"))){
validate3473.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(((((((key0 === "definition") || (key0 === "control")) || (key0 === "pid")) || (key0 === "expected")) || (key0 === "inbox_offset")) || (key0 === "outbox_offset")) || (key0 === "journal_group"))){
validate3473.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.definition !== undefined){
const _errs2 = errors;
if(!(validate3474(data.definition, {instancePath:instancePath+"/definition",parentData:data,parentDataProperty:"definition",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3474.errors : vErrors.concat(validate3474.errors);
errors = vErrors.length;
}
var valid0 = _errs2 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.control !== undefined){
const _errs3 = errors;
if(!(validate3476(data.control, {instancePath:instancePath+"/control",parentData:data,parentDataProperty:"control",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3476.errors : vErrors.concat(validate3476.errors);
errors = vErrors.length;
}
var valid0 = _errs3 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.pid !== undefined){
const _errs4 = errors;
if(!(validate3483(data.pid, {instancePath:instancePath+"/pid",parentData:data,parentDataProperty:"pid",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3483.errors : vErrors.concat(validate3483.errors);
errors = vErrors.length;
}
var valid0 = _errs4 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.expected !== undefined){
const _errs5 = errors;
if(!(validate3498(data.expected, {instancePath:instancePath+"/expected",parentData:data,parentDataProperty:"expected",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3498.errors : vErrors.concat(validate3498.errors);
errors = vErrors.length;
}
var valid0 = _errs5 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.inbox_offset !== undefined){
const _errs6 = errors;
if(!(validate3498(data.inbox_offset, {instancePath:instancePath+"/inbox_offset",parentData:data,parentDataProperty:"inbox_offset",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3498.errors : vErrors.concat(validate3498.errors);
errors = vErrors.length;
}
var valid0 = _errs6 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.outbox_offset !== undefined){
const _errs7 = errors;
if(!(validate3498(data.outbox_offset, {instancePath:instancePath+"/outbox_offset",parentData:data,parentDataProperty:"outbox_offset",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3498.errors : vErrors.concat(validate3498.errors);
errors = vErrors.length;
}
var valid0 = _errs7 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.journal_group !== undefined){
const _errs8 = errors;
if(!(validate3498(data.journal_group, {instancePath:instancePath+"/journal_group",parentData:data,parentDataProperty:"journal_group",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3498.errors : vErrors.concat(validate3498.errors);
errors = vErrors.length;
}
var valid0 = _errs8 === errors;
}
else {
var valid0 = true;
}
}
}
}
}
}
}
}
}
}
else {
validate3473.errors = [{}];
return false;
}
}
validate3473.errors = vErrors;
return errors === 0;
}
validate3473.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};

export const ActorResponse = validate3504;
const schema953 = {"type":"object","additionalProperties":false,"properties":{"actor":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"pid":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"code":{"$ref":"#/$defs/ActorResponse/$defs/T2"},"activation":{"$ref":"#/$defs/ActorResponse/$defs/T3"},"behavior":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"control":{"$ref":"#/$defs/ActorResponse/$defs/T5"},"state":{"$ref":"#/$defs/ActorResponse/$defs/T5"},"table":{"$ref":"#/$defs/ActorResponse/$defs/T5"},"document":{"$ref":"#/$defs/ActorResponse/$defs/T9"},"inbox":{"$ref":"#/$defs/ActorResponse/$defs/T12"},"journal":{"$ref":"#/$defs/ActorResponse/$defs/T13"},"outbox":{"$ref":"#/$defs/ActorResponse/$defs/T12"},"journal_group":{"$ref":"#/$defs/ActorResponse/$defs/T21"},"progress":{"$ref":"#/$defs/ActorResponse/$defs/T24"},"head_revision":{"$ref":"#/$defs/ActorResponse/$defs/T32"},"policy_revision":{"$ref":"#/$defs/ActorResponse/$defs/T1"}},"required":["actor","pid","code","activation","behavior","control","state","table","document","inbox","journal","outbox","journal_group","progress","head_revision","policy_revision"]};
const func1 = Object.prototype.hasOwnProperty;
const schema954 = {"type":"string","maxLength":262144};

function validate3505(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3505.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(errors === 0){
if(typeof data === "string"){
if(func3(data) > 262144){
validate3505.errors = [{}];
return false;
}
}
else {
validate3505.errors = [{}];
return false;
}
}
validate3505.errors = vErrors;
return errors === 0;
}
validate3505.evaluated = {"dynamicProps":false,"dynamicItems":false};

const schema24 = {"type":"integer","minimum":0,"maximum":4294967295};

function validate3508(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3508.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(!(((typeof data == "number") && (!(data % 1) && !isNaN(data))) && (isFinite(data)))){
validate3508.errors = [{}];
return false;
}
if(errors === 0){
if((typeof data == "number") && (isFinite(data))){
if(data > 4294967295 || isNaN(data)){
validate3508.errors = [{}];
return false;
}
else {
if(data < 0 || isNaN(data)){
validate3508.errors = [{}];
return false;
}
}
}
}
validate3508.errors = vErrors;
return errors === 0;
}
validate3508.evaluated = {"dynamicProps":false,"dynamicItems":false};

const schema956 = {"type":"object","additionalProperties":false,"properties":{"generation":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"lifecycle":{"$ref":"#/$defs/ActorResponse/$defs/T4"},"code":{"$ref":"#/$defs/ActorResponse/$defs/T2"},"position":{"$ref":"#/$defs/ActorResponse/$defs/T1"}},"required":["generation","lifecycle","code","position"]};
const schema71 = {"type":"string","enum":["running","terminated","expired"]};

function validate3512(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3512.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(typeof data !== "string"){
validate3512.errors = [{}];
return false;
}
if(!(((data === "running") || (data === "terminated")) || (data === "expired"))){
validate3512.errors = [{}];
return false;
}
validate3512.errors = vErrors;
return errors === 0;
}
validate3512.evaluated = {"dynamicProps":false,"dynamicItems":false};


function validate3510(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3510.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(errors === 0){
if(data && typeof data == "object" && !Array.isArray(data)){
let missing0;
if(((((data.generation === undefined) && (missing0 = "generation")) || ((data.lifecycle === undefined) && (missing0 = "lifecycle"))) || ((data.code === undefined) && (missing0 = "code"))) || ((data.position === undefined) && (missing0 = "position"))){
validate3510.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!((((key0 === "generation") || (key0 === "lifecycle")) || (key0 === "code")) || (key0 === "position"))){
validate3510.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.generation !== undefined){
const _errs2 = errors;
if(!(validate3505(data.generation, {instancePath:instancePath+"/generation",parentData:data,parentDataProperty:"generation",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3505.errors : vErrors.concat(validate3505.errors);
errors = vErrors.length;
}
var valid0 = _errs2 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.lifecycle !== undefined){
const _errs3 = errors;
if(!(validate3512(data.lifecycle, {instancePath:instancePath+"/lifecycle",parentData:data,parentDataProperty:"lifecycle",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3512.errors : vErrors.concat(validate3512.errors);
errors = vErrors.length;
}
var valid0 = _errs3 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.code !== undefined){
const _errs4 = errors;
if(!(validate3508(data.code, {instancePath:instancePath+"/code",parentData:data,parentDataProperty:"code",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3508.errors : vErrors.concat(validate3508.errors);
errors = vErrors.length;
}
var valid0 = _errs4 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.position !== undefined){
const _errs5 = errors;
if(!(validate3505(data.position, {instancePath:instancePath+"/position",parentData:data,parentDataProperty:"position",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3505.errors : vErrors.concat(validate3505.errors);
errors = vErrors.length;
}
var valid0 = _errs5 === errors;
}
else {
var valid0 = true;
}
}
}
}
}
}
}
else {
validate3510.errors = [{}];
return false;
}
}
validate3510.errors = vErrors;
return errors === 0;
}
validate3510.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};

const schema958 = {"type":"object","additionalProperties":false,"properties":{"object":{"$ref":"#/$defs/ActorResponse/$defs/T6"},"revision":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"digest":{"$ref":"#/$defs/ActorResponse/$defs/T1"}},"required":["object","revision","digest"]};
const schema959 = {"type":"object","additionalProperties":false,"properties":{"scope":{"$ref":"#/$defs/ActorResponse/$defs/T7"},"branch":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"object":{"$ref":"#/$defs/ActorResponse/$defs/T1"}},"required":["scope","branch","object"]};
const schema960 = {"type":"object","additionalProperties":false,"properties":{"realm":{"$ref":"#/$defs/ActorResponse/$defs/T8"},"resource":{"$ref":"#/$defs/ActorResponse/$defs/T8"},"catalog":{"$ref":"#/$defs/ActorResponse/$defs/T1"}},"required":["realm","resource","catalog"]};

function validate3521(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3521.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(!(((typeof data == "number") && (!(data % 1) && !isNaN(data))) && (isFinite(data)))){
validate3521.errors = [{}];
return false;
}
if(errors === 0){
if((typeof data == "number") && (isFinite(data))){
if(data > 9007199254740991 || isNaN(data)){
validate3521.errors = [{}];
return false;
}
else {
if(data < 0 || isNaN(data)){
validate3521.errors = [{}];
return false;
}
}
}
}
validate3521.errors = vErrors;
return errors === 0;
}
validate3521.evaluated = {"dynamicProps":false,"dynamicItems":false};


function validate3520(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3520.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(errors === 0){
if(data && typeof data == "object" && !Array.isArray(data)){
let missing0;
if((((data.realm === undefined) && (missing0 = "realm")) || ((data.resource === undefined) && (missing0 = "resource"))) || ((data.catalog === undefined) && (missing0 = "catalog"))){
validate3520.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(((key0 === "realm") || (key0 === "resource")) || (key0 === "catalog"))){
validate3520.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.realm !== undefined){
const _errs2 = errors;
if(!(validate3521(data.realm, {instancePath:instancePath+"/realm",parentData:data,parentDataProperty:"realm",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3521.errors : vErrors.concat(validate3521.errors);
errors = vErrors.length;
}
var valid0 = _errs2 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.resource !== undefined){
const _errs3 = errors;
if(!(validate3521(data.resource, {instancePath:instancePath+"/resource",parentData:data,parentDataProperty:"resource",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3521.errors : vErrors.concat(validate3521.errors);
errors = vErrors.length;
}
var valid0 = _errs3 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.catalog !== undefined){
const _errs4 = errors;
if(!(validate3505(data.catalog, {instancePath:instancePath+"/catalog",parentData:data,parentDataProperty:"catalog",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3505.errors : vErrors.concat(validate3505.errors);
errors = vErrors.length;
}
var valid0 = _errs4 === errors;
}
else {
var valid0 = true;
}
}
}
}
}
}
else {
validate3520.errors = [{}];
return false;
}
}
validate3520.errors = vErrors;
return errors === 0;
}
validate3520.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};


function validate3519(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3519.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(errors === 0){
if(data && typeof data == "object" && !Array.isArray(data)){
let missing0;
if((((data.scope === undefined) && (missing0 = "scope")) || ((data.branch === undefined) && (missing0 = "branch"))) || ((data.object === undefined) && (missing0 = "object"))){
validate3519.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(((key0 === "scope") || (key0 === "branch")) || (key0 === "object"))){
validate3519.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.scope !== undefined){
const _errs2 = errors;
if(!(validate3520(data.scope, {instancePath:instancePath+"/scope",parentData:data,parentDataProperty:"scope",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3520.errors : vErrors.concat(validate3520.errors);
errors = vErrors.length;
}
var valid0 = _errs2 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.branch !== undefined){
const _errs3 = errors;
if(!(validate3505(data.branch, {instancePath:instancePath+"/branch",parentData:data,parentDataProperty:"branch",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3505.errors : vErrors.concat(validate3505.errors);
errors = vErrors.length;
}
var valid0 = _errs3 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.object !== undefined){
const _errs4 = errors;
if(!(validate3505(data.object, {instancePath:instancePath+"/object",parentData:data,parentDataProperty:"object",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3505.errors : vErrors.concat(validate3505.errors);
errors = vErrors.length;
}
var valid0 = _errs4 === errors;
}
else {
var valid0 = true;
}
}
}
}
}
}
else {
validate3519.errors = [{}];
return false;
}
}
validate3519.errors = vErrors;
return errors === 0;
}
validate3519.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};


function validate3518(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3518.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(errors === 0){
if(data && typeof data == "object" && !Array.isArray(data)){
let missing0;
if((((data.object === undefined) && (missing0 = "object")) || ((data.revision === undefined) && (missing0 = "revision"))) || ((data.digest === undefined) && (missing0 = "digest"))){
validate3518.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(((key0 === "object") || (key0 === "revision")) || (key0 === "digest"))){
validate3518.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.object !== undefined){
const _errs2 = errors;
if(!(validate3519(data.object, {instancePath:instancePath+"/object",parentData:data,parentDataProperty:"object",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3519.errors : vErrors.concat(validate3519.errors);
errors = vErrors.length;
}
var valid0 = _errs2 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.revision !== undefined){
const _errs3 = errors;
if(!(validate3505(data.revision, {instancePath:instancePath+"/revision",parentData:data,parentDataProperty:"revision",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3505.errors : vErrors.concat(validate3505.errors);
errors = vErrors.length;
}
var valid0 = _errs3 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.digest !== undefined){
const _errs4 = errors;
if(!(validate3505(data.digest, {instancePath:instancePath+"/digest",parentData:data,parentDataProperty:"digest",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3505.errors : vErrors.concat(validate3505.errors);
errors = vErrors.length;
}
var valid0 = _errs4 === errors;
}
else {
var valid0 = true;
}
}
}
}
}
}
else {
validate3518.errors = [{}];
return false;
}
}
validate3518.errors = vErrors;
return errors === 0;
}
validate3518.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};

const schema962 = {"anyOf":[{"$ref":"#/$defs/ActorResponse/$defs/T10"},{"type":"null"}]};
const schema963 = {"type":"object","additionalProperties":false,"properties":{"definition":{"$ref":"#/$defs/ActorResponse/$defs/T11"},"interpretation":{"$ref":"#/$defs/ActorResponse/$defs/T5"},"partition":{"$ref":"#/$defs/ActorResponse/$defs/T2"}},"required":["definition","interpretation","partition"]};

function validate3536(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3536.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(typeof data !== "string"){
validate3536.errors = [{}];
return false;
}
if(!(data === "bbc1b2f4662aba1ad7be4b244789eac1b0ab652645f02ff2e67998ada54d0b03")){
validate3536.errors = [{}];
return false;
}
validate3536.errors = vErrors;
return errors === 0;
}
validate3536.evaluated = {"dynamicProps":false,"dynamicItems":false};


function validate3535(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3535.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(errors === 0){
if(data && typeof data == "object" && !Array.isArray(data)){
let missing0;
if((((data.definition === undefined) && (missing0 = "definition")) || ((data.interpretation === undefined) && (missing0 = "interpretation"))) || ((data.partition === undefined) && (missing0 = "partition"))){
validate3535.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(((key0 === "definition") || (key0 === "interpretation")) || (key0 === "partition"))){
validate3535.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.definition !== undefined){
const _errs2 = errors;
if(!(validate3536(data.definition, {instancePath:instancePath+"/definition",parentData:data,parentDataProperty:"definition",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3536.errors : vErrors.concat(validate3536.errors);
errors = vErrors.length;
}
var valid0 = _errs2 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.interpretation !== undefined){
const _errs3 = errors;
if(!(validate3518(data.interpretation, {instancePath:instancePath+"/interpretation",parentData:data,parentDataProperty:"interpretation",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3518.errors : vErrors.concat(validate3518.errors);
errors = vErrors.length;
}
var valid0 = _errs3 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.partition !== undefined){
const _errs4 = errors;
if(!(validate3508(data.partition, {instancePath:instancePath+"/partition",parentData:data,parentDataProperty:"partition",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3508.errors : vErrors.concat(validate3508.errors);
errors = vErrors.length;
}
var valid0 = _errs4 === errors;
}
else {
var valid0 = true;
}
}
}
}
}
}
else {
validate3535.errors = [{}];
return false;
}
}
validate3535.errors = vErrors;
return errors === 0;
}
validate3535.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};


function validate3534(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3534.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
const _errs0 = errors;
let valid0 = false;
const _errs1 = errors;
if(!(validate3535(data, {instancePath,parentData,parentDataProperty,rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3535.errors : vErrors.concat(validate3535.errors);
errors = vErrors.length;
}
var _valid0 = _errs1 === errors;
valid0 = valid0 || _valid0;
if(_valid0){
var props0 = true;
}
const _errs2 = errors;
if(data !== null){
const err0 = {};
if(vErrors === null){
vErrors = [err0];
}
else {
vErrors.push(err0);
}
errors++;
}
var _valid0 = _errs2 === errors;
valid0 = valid0 || _valid0;
if(!valid0){
const err1 = {};
if(vErrors === null){
vErrors = [err1];
}
else {
vErrors.push(err1);
}
errors++;
validate3534.errors = vErrors;
return false;
}
else {
errors = _errs0;
if(vErrors !== null){
if(_errs0){
vErrors.length = _errs0;
}
else {
vErrors = null;
}
}
}
validate3534.errors = vErrors;
evaluated0.props = props0;
return errors === 0;
}
validate3534.evaluated = {"dynamicProps":true,"dynamicItems":false};

const schema965 = {"type":"object","additionalProperties":false,"properties":{"cut":{"$ref":"#/$defs/ActorResponse/$defs/T13"},"scheduled":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"active":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"blocked":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"terminal":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"item":{"$ref":"#/$defs/ActorResponse/$defs/T15"}},"required":["cut","scheduled","active","blocked","terminal","item"]};
const schema966 = {"type":"object","additionalProperties":false,"properties":{"target":{"$ref":"#/$defs/ActorResponse/$defs/T10"},"accepted":{"$ref":"#/$defs/ActorResponse/$defs/T14"},"retained_from":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"next":{"$ref":"#/$defs/ActorResponse/$defs/T1"}},"required":["target","accepted","retained_from","next"]};
const schema967 = {"type":"object","additionalProperties":false,"properties":{"partition":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"next_lsn":{"$ref":"#/$defs/ActorResponse/$defs/T1"}},"required":["partition","next_lsn"]};

function validate3545(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3545.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(errors === 0){
if(data && typeof data == "object" && !Array.isArray(data)){
let missing0;
if(((data.partition === undefined) && (missing0 = "partition")) || ((data.next_lsn === undefined) && (missing0 = "next_lsn"))){
validate3545.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!((key0 === "partition") || (key0 === "next_lsn"))){
validate3545.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.partition !== undefined){
const _errs2 = errors;
if(!(validate3505(data.partition, {instancePath:instancePath+"/partition",parentData:data,parentDataProperty:"partition",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3505.errors : vErrors.concat(validate3505.errors);
errors = vErrors.length;
}
var valid0 = _errs2 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.next_lsn !== undefined){
const _errs3 = errors;
if(!(validate3505(data.next_lsn, {instancePath:instancePath+"/next_lsn",parentData:data,parentDataProperty:"next_lsn",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3505.errors : vErrors.concat(validate3505.errors);
errors = vErrors.length;
}
var valid0 = _errs3 === errors;
}
else {
var valid0 = true;
}
}
}
}
}
else {
validate3545.errors = [{}];
return false;
}
}
validate3545.errors = vErrors;
return errors === 0;
}
validate3545.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};


function validate3543(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3543.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(errors === 0){
if(data && typeof data == "object" && !Array.isArray(data)){
let missing0;
if(((((data.target === undefined) && (missing0 = "target")) || ((data.accepted === undefined) && (missing0 = "accepted"))) || ((data.retained_from === undefined) && (missing0 = "retained_from"))) || ((data.next === undefined) && (missing0 = "next"))){
validate3543.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!((((key0 === "target") || (key0 === "accepted")) || (key0 === "retained_from")) || (key0 === "next"))){
validate3543.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.target !== undefined){
const _errs2 = errors;
if(!(validate3535(data.target, {instancePath:instancePath+"/target",parentData:data,parentDataProperty:"target",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3535.errors : vErrors.concat(validate3535.errors);
errors = vErrors.length;
}
var valid0 = _errs2 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.accepted !== undefined){
const _errs3 = errors;
if(!(validate3545(data.accepted, {instancePath:instancePath+"/accepted",parentData:data,parentDataProperty:"accepted",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3545.errors : vErrors.concat(validate3545.errors);
errors = vErrors.length;
}
var valid0 = _errs3 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.retained_from !== undefined){
const _errs4 = errors;
if(!(validate3505(data.retained_from, {instancePath:instancePath+"/retained_from",parentData:data,parentDataProperty:"retained_from",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3505.errors : vErrors.concat(validate3505.errors);
errors = vErrors.length;
}
var valid0 = _errs4 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.next !== undefined){
const _errs5 = errors;
if(!(validate3505(data.next, {instancePath:instancePath+"/next",parentData:data,parentDataProperty:"next",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3505.errors : vErrors.concat(validate3505.errors);
errors = vErrors.length;
}
var valid0 = _errs5 === errors;
}
else {
var valid0 = true;
}
}
}
}
}
}
}
else {
validate3543.errors = [{}];
return false;
}
}
validate3543.errors = vErrors;
return errors === 0;
}
validate3543.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};

const schema968 = {"anyOf":[{"$ref":"#/$defs/ActorResponse/$defs/T16"},{"type":"null"}]};
const schema969 = {"type":"object","additionalProperties":false,"properties":{"offset":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"state":{"$ref":"#/$defs/ActorResponse/$defs/T17"},"visible_ms":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"attempts":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"lease_epoch":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"expires_ms":{"$ref":"#/$defs/ActorResponse/$defs/T18"},"blocked":{"$ref":"#/$defs/ActorResponse/$defs/T19"},"blocked_after_ms":{"$ref":"#/$defs/ActorResponse/$defs/T18"}},"required":["offset","state","visible_ms","attempts","lease_epoch","expires_ms","blocked","blocked_after_ms"]};
const schema970 = {"type":"string","enum":["available","acquired","acked","archived"]};

function validate3559(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3559.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(typeof data !== "string"){
validate3559.errors = [{}];
return false;
}
if(!((((data === "available") || (data === "acquired")) || (data === "acked")) || (data === "archived"))){
validate3559.errors = [{}];
return false;
}
validate3559.errors = vErrors;
return errors === 0;
}
validate3559.evaluated = {"dynamicProps":false,"dynamicItems":false};

const schema971 = {"anyOf":[{"$ref":"#/$defs/ActorResponse/$defs/T1"},{"type":"null"}]};

function validate3564(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3564.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
const _errs0 = errors;
let valid0 = false;
const _errs1 = errors;
if(!(validate3505(data, {instancePath,parentData,parentDataProperty,rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3505.errors : vErrors.concat(validate3505.errors);
errors = vErrors.length;
}
var _valid0 = _errs1 === errors;
valid0 = valid0 || _valid0;
const _errs2 = errors;
if(data !== null){
const err0 = {};
if(vErrors === null){
vErrors = [err0];
}
else {
vErrors.push(err0);
}
errors++;
}
var _valid0 = _errs2 === errors;
valid0 = valid0 || _valid0;
if(!valid0){
const err1 = {};
if(vErrors === null){
vErrors = [err1];
}
else {
vErrors.push(err1);
}
errors++;
validate3564.errors = vErrors;
return false;
}
else {
errors = _errs0;
if(vErrors !== null){
if(_errs0){
vErrors.length = _errs0;
}
else {
vErrors = null;
}
}
}
validate3564.errors = vErrors;
return errors === 0;
}
validate3564.evaluated = {"dynamicProps":false,"dynamicItems":false};

const schema972 = {"oneOf":[{"type":"object","additionalProperties":false,"required":["none"],"properties":{"none":{"$ref":"#/$defs/ActorResponse/$defs/T20"}}},{"type":"object","additionalProperties":false,"required":["exhausted"],"properties":{"exhausted":{"$ref":"#/$defs/ActorResponse/$defs/T20"}}},{"type":"object","additionalProperties":false,"required":["dead_letter"],"properties":{"dead_letter":{"$ref":"#/$defs/ActorResponse/$defs/T5"}}}]};
const schema973 = {"type":"object","maxProperties":0};

function validate3568(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3568.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(errors === 0){
if(data && typeof data == "object" && !Array.isArray(data)){
if(Object.keys(data).length > 0){
validate3568.errors = [{}];
return false;
}
}
else {
validate3568.errors = [{}];
return false;
}
}
validate3568.errors = vErrors;
return errors === 0;
}
validate3568.evaluated = {"dynamicProps":false,"dynamicItems":false};


function validate3567(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3567.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
const _errs0 = errors;
let valid0 = false;
let passing0 = null;
const _errs1 = errors;
if(errors === _errs1){
if(data && typeof data == "object" && !Array.isArray(data)){
let missing0;
if((data.none === undefined) && (missing0 = "none")){
const err0 = {};
if(vErrors === null){
vErrors = [err0];
}
else {
vErrors.push(err0);
}
errors++;
}
else {
const _errs3 = errors;
for(const key0 in data){
if(!(key0 === "none")){
const err1 = {};
if(vErrors === null){
vErrors = [err1];
}
else {
vErrors.push(err1);
}
errors++;
break;
}
}
if(_errs3 === errors){
if(data.none !== undefined){
if(!(validate3568(data.none, {instancePath:instancePath+"/none",parentData:data,parentDataProperty:"none",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3568.errors : vErrors.concat(validate3568.errors);
errors = vErrors.length;
}
}
}
}
}
else {
const err2 = {};
if(vErrors === null){
vErrors = [err2];
}
else {
vErrors.push(err2);
}
errors++;
}
}
var _valid0 = _errs1 === errors;
if(_valid0){
valid0 = true;
passing0 = 0;
var props0 = true;
}
const _errs5 = errors;
if(errors === _errs5){
if(data && typeof data == "object" && !Array.isArray(data)){
let missing1;
if((data.exhausted === undefined) && (missing1 = "exhausted")){
const err3 = {};
if(vErrors === null){
vErrors = [err3];
}
else {
vErrors.push(err3);
}
errors++;
}
else {
const _errs7 = errors;
for(const key1 in data){
if(!(key1 === "exhausted")){
const err4 = {};
if(vErrors === null){
vErrors = [err4];
}
else {
vErrors.push(err4);
}
errors++;
break;
}
}
if(_errs7 === errors){
if(data.exhausted !== undefined){
if(!(validate3568(data.exhausted, {instancePath:instancePath+"/exhausted",parentData:data,parentDataProperty:"exhausted",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3568.errors : vErrors.concat(validate3568.errors);
errors = vErrors.length;
}
}
}
}
}
else {
const err5 = {};
if(vErrors === null){
vErrors = [err5];
}
else {
vErrors.push(err5);
}
errors++;
}
}
var _valid0 = _errs5 === errors;
if(_valid0 && valid0){
valid0 = false;
passing0 = [passing0, 1];
}
else {
if(_valid0){
valid0 = true;
passing0 = 1;
if(props0 !== true){
props0 = true;
}
}
const _errs9 = errors;
if(errors === _errs9){
if(data && typeof data == "object" && !Array.isArray(data)){
let missing2;
if((data.dead_letter === undefined) && (missing2 = "dead_letter")){
const err6 = {};
if(vErrors === null){
vErrors = [err6];
}
else {
vErrors.push(err6);
}
errors++;
}
else {
const _errs11 = errors;
for(const key2 in data){
if(!(key2 === "dead_letter")){
const err7 = {};
if(vErrors === null){
vErrors = [err7];
}
else {
vErrors.push(err7);
}
errors++;
break;
}
}
if(_errs11 === errors){
if(data.dead_letter !== undefined){
if(!(validate3518(data.dead_letter, {instancePath:instancePath+"/dead_letter",parentData:data,parentDataProperty:"dead_letter",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3518.errors : vErrors.concat(validate3518.errors);
errors = vErrors.length;
}
}
}
}
}
else {
const err8 = {};
if(vErrors === null){
vErrors = [err8];
}
else {
vErrors.push(err8);
}
errors++;
}
}
var _valid0 = _errs9 === errors;
if(_valid0 && valid0){
valid0 = false;
passing0 = [passing0, 2];
}
else {
if(_valid0){
valid0 = true;
passing0 = 2;
if(props0 !== true){
props0 = true;
}
}
}
}
if(!valid0){
const err9 = {};
if(vErrors === null){
vErrors = [err9];
}
else {
vErrors.push(err9);
}
errors++;
validate3567.errors = vErrors;
return false;
}
else {
errors = _errs0;
if(vErrors !== null){
if(_errs0){
vErrors.length = _errs0;
}
else {
vErrors = null;
}
}
}
validate3567.errors = vErrors;
evaluated0.props = props0;
return errors === 0;
}
validate3567.evaluated = {"dynamicProps":true,"dynamicItems":false};


function validate3557(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3557.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(errors === 0){
if(data && typeof data == "object" && !Array.isArray(data)){
let missing0;
if(((((((((data.offset === undefined) && (missing0 = "offset")) || ((data.state === undefined) && (missing0 = "state"))) || ((data.visible_ms === undefined) && (missing0 = "visible_ms"))) || ((data.attempts === undefined) && (missing0 = "attempts"))) || ((data.lease_epoch === undefined) && (missing0 = "lease_epoch"))) || ((data.expires_ms === undefined) && (missing0 = "expires_ms"))) || ((data.blocked === undefined) && (missing0 = "blocked"))) || ((data.blocked_after_ms === undefined) && (missing0 = "blocked_after_ms"))){
validate3557.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!((((((((key0 === "offset") || (key0 === "state")) || (key0 === "visible_ms")) || (key0 === "attempts")) || (key0 === "lease_epoch")) || (key0 === "expires_ms")) || (key0 === "blocked")) || (key0 === "blocked_after_ms"))){
validate3557.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.offset !== undefined){
const _errs2 = errors;
if(!(validate3505(data.offset, {instancePath:instancePath+"/offset",parentData:data,parentDataProperty:"offset",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3505.errors : vErrors.concat(validate3505.errors);
errors = vErrors.length;
}
var valid0 = _errs2 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.state !== undefined){
const _errs3 = errors;
if(!(validate3559(data.state, {instancePath:instancePath+"/state",parentData:data,parentDataProperty:"state",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3559.errors : vErrors.concat(validate3559.errors);
errors = vErrors.length;
}
var valid0 = _errs3 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.visible_ms !== undefined){
const _errs4 = errors;
if(!(validate3505(data.visible_ms, {instancePath:instancePath+"/visible_ms",parentData:data,parentDataProperty:"visible_ms",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3505.errors : vErrors.concat(validate3505.errors);
errors = vErrors.length;
}
var valid0 = _errs4 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.attempts !== undefined){
const _errs5 = errors;
if(!(validate3505(data.attempts, {instancePath:instancePath+"/attempts",parentData:data,parentDataProperty:"attempts",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3505.errors : vErrors.concat(validate3505.errors);
errors = vErrors.length;
}
var valid0 = _errs5 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.lease_epoch !== undefined){
const _errs6 = errors;
if(!(validate3505(data.lease_epoch, {instancePath:instancePath+"/lease_epoch",parentData:data,parentDataProperty:"lease_epoch",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3505.errors : vErrors.concat(validate3505.errors);
errors = vErrors.length;
}
var valid0 = _errs6 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.expires_ms !== undefined){
const _errs7 = errors;
if(!(validate3564(data.expires_ms, {instancePath:instancePath+"/expires_ms",parentData:data,parentDataProperty:"expires_ms",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3564.errors : vErrors.concat(validate3564.errors);
errors = vErrors.length;
}
var valid0 = _errs7 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.blocked !== undefined){
const _errs8 = errors;
if(!(validate3567(data.blocked, {instancePath:instancePath+"/blocked",parentData:data,parentDataProperty:"blocked",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3567.errors : vErrors.concat(validate3567.errors);
errors = vErrors.length;
}
var valid0 = _errs8 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.blocked_after_ms !== undefined){
const _errs9 = errors;
if(!(validate3564(data.blocked_after_ms, {instancePath:instancePath+"/blocked_after_ms",parentData:data,parentDataProperty:"blocked_after_ms",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3564.errors : vErrors.concat(validate3564.errors);
errors = vErrors.length;
}
var valid0 = _errs9 === errors;
}
else {
var valid0 = true;
}
}
}
}
}
}
}
}
}
}
}
else {
validate3557.errors = [{}];
return false;
}
}
validate3557.errors = vErrors;
return errors === 0;
}
validate3557.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};


function validate3556(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3556.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
const _errs0 = errors;
let valid0 = false;
const _errs1 = errors;
if(!(validate3557(data, {instancePath,parentData,parentDataProperty,rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3557.errors : vErrors.concat(validate3557.errors);
errors = vErrors.length;
}
var _valid0 = _errs1 === errors;
valid0 = valid0 || _valid0;
if(_valid0){
var props0 = true;
}
const _errs2 = errors;
if(data !== null){
const err0 = {};
if(vErrors === null){
vErrors = [err0];
}
else {
vErrors.push(err0);
}
errors++;
}
var _valid0 = _errs2 === errors;
valid0 = valid0 || _valid0;
if(!valid0){
const err1 = {};
if(vErrors === null){
vErrors = [err1];
}
else {
vErrors.push(err1);
}
errors++;
validate3556.errors = vErrors;
return false;
}
else {
errors = _errs0;
if(vErrors !== null){
if(_errs0){
vErrors.length = _errs0;
}
else {
vErrors = null;
}
}
}
validate3556.errors = vErrors;
evaluated0.props = props0;
return errors === 0;
}
validate3556.evaluated = {"dynamicProps":true,"dynamicItems":false};


function validate3542(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3542.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(errors === 0){
if(data && typeof data == "object" && !Array.isArray(data)){
let missing0;
if(((((((data.cut === undefined) && (missing0 = "cut")) || ((data.scheduled === undefined) && (missing0 = "scheduled"))) || ((data.active === undefined) && (missing0 = "active"))) || ((data.blocked === undefined) && (missing0 = "blocked"))) || ((data.terminal === undefined) && (missing0 = "terminal"))) || ((data.item === undefined) && (missing0 = "item"))){
validate3542.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!((((((key0 === "cut") || (key0 === "scheduled")) || (key0 === "active")) || (key0 === "blocked")) || (key0 === "terminal")) || (key0 === "item"))){
validate3542.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.cut !== undefined){
const _errs2 = errors;
if(!(validate3543(data.cut, {instancePath:instancePath+"/cut",parentData:data,parentDataProperty:"cut",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3543.errors : vErrors.concat(validate3543.errors);
errors = vErrors.length;
}
var valid0 = _errs2 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.scheduled !== undefined){
const _errs3 = errors;
if(!(validate3505(data.scheduled, {instancePath:instancePath+"/scheduled",parentData:data,parentDataProperty:"scheduled",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3505.errors : vErrors.concat(validate3505.errors);
errors = vErrors.length;
}
var valid0 = _errs3 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.active !== undefined){
const _errs4 = errors;
if(!(validate3505(data.active, {instancePath:instancePath+"/active",parentData:data,parentDataProperty:"active",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3505.errors : vErrors.concat(validate3505.errors);
errors = vErrors.length;
}
var valid0 = _errs4 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.blocked !== undefined){
const _errs5 = errors;
if(!(validate3505(data.blocked, {instancePath:instancePath+"/blocked",parentData:data,parentDataProperty:"blocked",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3505.errors : vErrors.concat(validate3505.errors);
errors = vErrors.length;
}
var valid0 = _errs5 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.terminal !== undefined){
const _errs6 = errors;
if(!(validate3505(data.terminal, {instancePath:instancePath+"/terminal",parentData:data,parentDataProperty:"terminal",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3505.errors : vErrors.concat(validate3505.errors);
errors = vErrors.length;
}
var valid0 = _errs6 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.item !== undefined){
const _errs7 = errors;
if(!(validate3556(data.item, {instancePath:instancePath+"/item",parentData:data,parentDataProperty:"item",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3556.errors : vErrors.concat(validate3556.errors);
errors = vErrors.length;
}
var valid0 = _errs7 === errors;
}
else {
var valid0 = true;
}
}
}
}
}
}
}
}
}
else {
validate3542.errors = [{}];
return false;
}
}
validate3542.errors = vErrors;
return errors === 0;
}
validate3542.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};

const schema974 = {"anyOf":[{"$ref":"#/$defs/ActorResponse/$defs/T22"},{"type":"null"}]};
const schema975 = {"type":"object","additionalProperties":false,"properties":{"target":{"$ref":"#/$defs/ActorResponse/$defs/T10"},"group":{"$ref":"#/$defs/ActorResponse/$defs/T23"},"next":{"$ref":"#/$defs/ActorResponse/$defs/T1"}},"required":["target","group","next"]};
const schema976 = {"type":"object","additionalProperties":false,"properties":{"id":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"generation":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"principal":{"$ref":"#/$defs/ActorResponse/$defs/T1"}},"required":["id","generation","principal"]};

function validate3582(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3582.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(errors === 0){
if(data && typeof data == "object" && !Array.isArray(data)){
let missing0;
if((((data.id === undefined) && (missing0 = "id")) || ((data.generation === undefined) && (missing0 = "generation"))) || ((data.principal === undefined) && (missing0 = "principal"))){
validate3582.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(((key0 === "id") || (key0 === "generation")) || (key0 === "principal"))){
validate3582.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.id !== undefined){
const _errs2 = errors;
if(!(validate3505(data.id, {instancePath:instancePath+"/id",parentData:data,parentDataProperty:"id",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3505.errors : vErrors.concat(validate3505.errors);
errors = vErrors.length;
}
var valid0 = _errs2 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.generation !== undefined){
const _errs3 = errors;
if(!(validate3505(data.generation, {instancePath:instancePath+"/generation",parentData:data,parentDataProperty:"generation",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3505.errors : vErrors.concat(validate3505.errors);
errors = vErrors.length;
}
var valid0 = _errs3 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.principal !== undefined){
const _errs4 = errors;
if(!(validate3505(data.principal, {instancePath:instancePath+"/principal",parentData:data,parentDataProperty:"principal",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3505.errors : vErrors.concat(validate3505.errors);
errors = vErrors.length;
}
var valid0 = _errs4 === errors;
}
else {
var valid0 = true;
}
}
}
}
}
}
else {
validate3582.errors = [{}];
return false;
}
}
validate3582.errors = vErrors;
return errors === 0;
}
validate3582.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};


function validate3580(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3580.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(errors === 0){
if(data && typeof data == "object" && !Array.isArray(data)){
let missing0;
if((((data.target === undefined) && (missing0 = "target")) || ((data.group === undefined) && (missing0 = "group"))) || ((data.next === undefined) && (missing0 = "next"))){
validate3580.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(((key0 === "target") || (key0 === "group")) || (key0 === "next"))){
validate3580.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.target !== undefined){
const _errs2 = errors;
if(!(validate3535(data.target, {instancePath:instancePath+"/target",parentData:data,parentDataProperty:"target",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3535.errors : vErrors.concat(validate3535.errors);
errors = vErrors.length;
}
var valid0 = _errs2 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.group !== undefined){
const _errs3 = errors;
if(!(validate3582(data.group, {instancePath:instancePath+"/group",parentData:data,parentDataProperty:"group",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3582.errors : vErrors.concat(validate3582.errors);
errors = vErrors.length;
}
var valid0 = _errs3 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.next !== undefined){
const _errs4 = errors;
if(!(validate3505(data.next, {instancePath:instancePath+"/next",parentData:data,parentDataProperty:"next",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3505.errors : vErrors.concat(validate3505.errors);
errors = vErrors.length;
}
var valid0 = _errs4 === errors;
}
else {
var valid0 = true;
}
}
}
}
}
}
else {
validate3580.errors = [{}];
return false;
}
}
validate3580.errors = vErrors;
return errors === 0;
}
validate3580.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};


function validate3579(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3579.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
const _errs0 = errors;
let valid0 = false;
const _errs1 = errors;
if(!(validate3580(data, {instancePath,parentData,parentDataProperty,rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3580.errors : vErrors.concat(validate3580.errors);
errors = vErrors.length;
}
var _valid0 = _errs1 === errors;
valid0 = valid0 || _valid0;
if(_valid0){
var props0 = true;
}
const _errs2 = errors;
if(data !== null){
const err0 = {};
if(vErrors === null){
vErrors = [err0];
}
else {
vErrors.push(err0);
}
errors++;
}
var _valid0 = _errs2 === errors;
valid0 = valid0 || _valid0;
if(!valid0){
const err1 = {};
if(vErrors === null){
vErrors = [err1];
}
else {
vErrors.push(err1);
}
errors++;
validate3579.errors = vErrors;
return false;
}
else {
errors = _errs0;
if(vErrors !== null){
if(_errs0){
vErrors.length = _errs0;
}
else {
vErrors = null;
}
}
}
validate3579.errors = vErrors;
evaluated0.props = props0;
return errors === 0;
}
validate3579.evaluated = {"dynamicProps":true,"dynamicItems":false};

const schema977 = {"type":"object","additionalProperties":false,"properties":{"next_turn":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"completed":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"initialized":{"$ref":"#/$defs/ActorResponse/$defs/T25"},"blocked":{"$ref":"#/$defs/ActorResponse/$defs/T25"},"retired":{"$ref":"#/$defs/ActorResponse/$defs/T25"},"failure":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"retries":{"$ref":"#/$defs/ActorResponse/$defs/T26"},"phase":{"$ref":"#/$defs/ActorResponse/$defs/T27"},"claim_turn":{"$ref":"#/$defs/ActorResponse/$defs/T18"},"input":{"$ref":"#/$defs/ActorResponse/$defs/T29"},"pending_release":{"$ref":"#/$defs/ActorResponse/$defs/T25"}},"required":["next_turn","completed","initialized","blocked","retired","failure","retries","phase","claim_turn","input","pending_release"]};
const schema978 = {"type":"boolean"};

function validate3593(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3593.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(typeof data !== "boolean"){
validate3593.errors = [{}];
return false;
}
validate3593.errors = vErrors;
return errors === 0;
}
validate3593.evaluated = {"dynamicProps":false,"dynamicItems":false};

const schema58 = {"type":"integer","minimum":0,"maximum":255};

function validate3598(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3598.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(!(((typeof data == "number") && (!(data % 1) && !isNaN(data))) && (isFinite(data)))){
validate3598.errors = [{}];
return false;
}
if(errors === 0){
if((typeof data == "number") && (isFinite(data))){
if(data > 255 || isNaN(data)){
validate3598.errors = [{}];
return false;
}
else {
if(data < 0 || isNaN(data)){
validate3598.errors = [{}];
return false;
}
}
}
}
validate3598.errors = vErrors;
return errors === 0;
}
validate3598.evaluated = {"dynamicProps":false,"dynamicItems":false};

const schema980 = {"anyOf":[{"$ref":"#/$defs/ActorResponse/$defs/T28"},{"type":"null"}]};
const schema981 = {"type":"string","enum":["beginning","claiming","reading","acquiring","handling","dispatched","staging","executing","committing","aborting","recovering"]};

function validate3601(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3601.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(typeof data !== "string"){
validate3601.errors = [{}];
return false;
}
if(!(((((((((((data === "beginning") || (data === "claiming")) || (data === "reading")) || (data === "acquiring")) || (data === "handling")) || (data === "dispatched")) || (data === "staging")) || (data === "executing")) || (data === "committing")) || (data === "aborting")) || (data === "recovering"))){
validate3601.errors = [{}];
return false;
}
validate3601.errors = vErrors;
return errors === 0;
}
validate3601.evaluated = {"dynamicProps":false,"dynamicItems":false};


function validate3600(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3600.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
const _errs0 = errors;
let valid0 = false;
const _errs1 = errors;
if(!(validate3601(data, {instancePath,parentData,parentDataProperty,rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3601.errors : vErrors.concat(validate3601.errors);
errors = vErrors.length;
}
var _valid0 = _errs1 === errors;
valid0 = valid0 || _valid0;
const _errs2 = errors;
if(data !== null){
const err0 = {};
if(vErrors === null){
vErrors = [err0];
}
else {
vErrors.push(err0);
}
errors++;
}
var _valid0 = _errs2 === errors;
valid0 = valid0 || _valid0;
if(!valid0){
const err1 = {};
if(vErrors === null){
vErrors = [err1];
}
else {
vErrors.push(err1);
}
errors++;
validate3600.errors = vErrors;
return false;
}
else {
errors = _errs0;
if(vErrors !== null){
if(_errs0){
vErrors.length = _errs0;
}
else {
vErrors = null;
}
}
}
validate3600.errors = vErrors;
return errors === 0;
}
validate3600.evaluated = {"dynamicProps":false,"dynamicItems":false};

const schema982 = {"anyOf":[{"$ref":"#/$defs/ActorResponse/$defs/T30"},{"type":"null"}]};
const schema983 = {"type":"object","additionalProperties":false,"properties":{"target":{"$ref":"#/$defs/ActorResponse/$defs/T10"},"operation":{"$ref":"#/$defs/ActorResponse/$defs/T31"},"ordinal":{"$ref":"#/$defs/ActorResponse/$defs/T2"}},"required":["target","operation","ordinal"]};
const schema984 = {"type":"object","additionalProperties":false,"properties":{"scope":{"$ref":"#/$defs/ActorResponse/$defs/T7"},"principal":{"$ref":"#/$defs/ActorResponse/$defs/T8"},"operation":{"$ref":"#/$defs/ActorResponse/$defs/T1"}},"required":["scope","principal","operation"]};

function validate3608(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3608.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(errors === 0){
if(data && typeof data == "object" && !Array.isArray(data)){
let missing0;
if((((data.scope === undefined) && (missing0 = "scope")) || ((data.principal === undefined) && (missing0 = "principal"))) || ((data.operation === undefined) && (missing0 = "operation"))){
validate3608.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(((key0 === "scope") || (key0 === "principal")) || (key0 === "operation"))){
validate3608.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.scope !== undefined){
const _errs2 = errors;
if(!(validate3520(data.scope, {instancePath:instancePath+"/scope",parentData:data,parentDataProperty:"scope",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3520.errors : vErrors.concat(validate3520.errors);
errors = vErrors.length;
}
var valid0 = _errs2 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.principal !== undefined){
const _errs3 = errors;
if(!(validate3521(data.principal, {instancePath:instancePath+"/principal",parentData:data,parentDataProperty:"principal",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3521.errors : vErrors.concat(validate3521.errors);
errors = vErrors.length;
}
var valid0 = _errs3 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.operation !== undefined){
const _errs4 = errors;
if(!(validate3505(data.operation, {instancePath:instancePath+"/operation",parentData:data,parentDataProperty:"operation",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3505.errors : vErrors.concat(validate3505.errors);
errors = vErrors.length;
}
var valid0 = _errs4 === errors;
}
else {
var valid0 = true;
}
}
}
}
}
}
else {
validate3608.errors = [{}];
return false;
}
}
validate3608.errors = vErrors;
return errors === 0;
}
validate3608.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};


function validate3606(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3606.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(errors === 0){
if(data && typeof data == "object" && !Array.isArray(data)){
let missing0;
if((((data.target === undefined) && (missing0 = "target")) || ((data.operation === undefined) && (missing0 = "operation"))) || ((data.ordinal === undefined) && (missing0 = "ordinal"))){
validate3606.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(((key0 === "target") || (key0 === "operation")) || (key0 === "ordinal"))){
validate3606.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.target !== undefined){
const _errs2 = errors;
if(!(validate3535(data.target, {instancePath:instancePath+"/target",parentData:data,parentDataProperty:"target",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3535.errors : vErrors.concat(validate3535.errors);
errors = vErrors.length;
}
var valid0 = _errs2 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.operation !== undefined){
const _errs3 = errors;
if(!(validate3608(data.operation, {instancePath:instancePath+"/operation",parentData:data,parentDataProperty:"operation",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3608.errors : vErrors.concat(validate3608.errors);
errors = vErrors.length;
}
var valid0 = _errs3 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.ordinal !== undefined){
const _errs4 = errors;
if(!(validate3508(data.ordinal, {instancePath:instancePath+"/ordinal",parentData:data,parentDataProperty:"ordinal",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3508.errors : vErrors.concat(validate3508.errors);
errors = vErrors.length;
}
var valid0 = _errs4 === errors;
}
else {
var valid0 = true;
}
}
}
}
}
}
else {
validate3606.errors = [{}];
return false;
}
}
validate3606.errors = vErrors;
return errors === 0;
}
validate3606.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};


function validate3605(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3605.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
const _errs0 = errors;
let valid0 = false;
const _errs1 = errors;
if(!(validate3606(data, {instancePath,parentData,parentDataProperty,rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3606.errors : vErrors.concat(validate3606.errors);
errors = vErrors.length;
}
var _valid0 = _errs1 === errors;
valid0 = valid0 || _valid0;
if(_valid0){
var props0 = true;
}
const _errs2 = errors;
if(data !== null){
const err0 = {};
if(vErrors === null){
vErrors = [err0];
}
else {
vErrors.push(err0);
}
errors++;
}
var _valid0 = _errs2 === errors;
valid0 = valid0 || _valid0;
if(!valid0){
const err1 = {};
if(vErrors === null){
vErrors = [err1];
}
else {
vErrors.push(err1);
}
errors++;
validate3605.errors = vErrors;
return false;
}
else {
errors = _errs0;
if(vErrors !== null){
if(_errs0){
vErrors.length = _errs0;
}
else {
vErrors = null;
}
}
}
validate3605.errors = vErrors;
evaluated0.props = props0;
return errors === 0;
}
validate3605.evaluated = {"dynamicProps":true,"dynamicItems":false};


function validate3590(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3590.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(errors === 0){
if(data && typeof data == "object" && !Array.isArray(data)){
let missing0;
if((((((((((((data.next_turn === undefined) && (missing0 = "next_turn")) || ((data.completed === undefined) && (missing0 = "completed"))) || ((data.initialized === undefined) && (missing0 = "initialized"))) || ((data.blocked === undefined) && (missing0 = "blocked"))) || ((data.retired === undefined) && (missing0 = "retired"))) || ((data.failure === undefined) && (missing0 = "failure"))) || ((data.retries === undefined) && (missing0 = "retries"))) || ((data.phase === undefined) && (missing0 = "phase"))) || ((data.claim_turn === undefined) && (missing0 = "claim_turn"))) || ((data.input === undefined) && (missing0 = "input"))) || ((data.pending_release === undefined) && (missing0 = "pending_release"))){
validate3590.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(func1.call(schema977.properties, key0))){
validate3590.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.next_turn !== undefined){
const _errs2 = errors;
if(!(validate3505(data.next_turn, {instancePath:instancePath+"/next_turn",parentData:data,parentDataProperty:"next_turn",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3505.errors : vErrors.concat(validate3505.errors);
errors = vErrors.length;
}
var valid0 = _errs2 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.completed !== undefined){
const _errs3 = errors;
if(!(validate3505(data.completed, {instancePath:instancePath+"/completed",parentData:data,parentDataProperty:"completed",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3505.errors : vErrors.concat(validate3505.errors);
errors = vErrors.length;
}
var valid0 = _errs3 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.initialized !== undefined){
const _errs4 = errors;
if(!(validate3593(data.initialized, {instancePath:instancePath+"/initialized",parentData:data,parentDataProperty:"initialized",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3593.errors : vErrors.concat(validate3593.errors);
errors = vErrors.length;
}
var valid0 = _errs4 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.blocked !== undefined){
const _errs5 = errors;
if(!(validate3593(data.blocked, {instancePath:instancePath+"/blocked",parentData:data,parentDataProperty:"blocked",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3593.errors : vErrors.concat(validate3593.errors);
errors = vErrors.length;
}
var valid0 = _errs5 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.retired !== undefined){
const _errs6 = errors;
if(!(validate3593(data.retired, {instancePath:instancePath+"/retired",parentData:data,parentDataProperty:"retired",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3593.errors : vErrors.concat(validate3593.errors);
errors = vErrors.length;
}
var valid0 = _errs6 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.failure !== undefined){
const _errs7 = errors;
if(!(validate3505(data.failure, {instancePath:instancePath+"/failure",parentData:data,parentDataProperty:"failure",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3505.errors : vErrors.concat(validate3505.errors);
errors = vErrors.length;
}
var valid0 = _errs7 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.retries !== undefined){
const _errs8 = errors;
if(!(validate3598(data.retries, {instancePath:instancePath+"/retries",parentData:data,parentDataProperty:"retries",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3598.errors : vErrors.concat(validate3598.errors);
errors = vErrors.length;
}
var valid0 = _errs8 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.phase !== undefined){
const _errs9 = errors;
if(!(validate3600(data.phase, {instancePath:instancePath+"/phase",parentData:data,parentDataProperty:"phase",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3600.errors : vErrors.concat(validate3600.errors);
errors = vErrors.length;
}
var valid0 = _errs9 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.claim_turn !== undefined){
const _errs10 = errors;
if(!(validate3564(data.claim_turn, {instancePath:instancePath+"/claim_turn",parentData:data,parentDataProperty:"claim_turn",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3564.errors : vErrors.concat(validate3564.errors);
errors = vErrors.length;
}
var valid0 = _errs10 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.input !== undefined){
const _errs11 = errors;
if(!(validate3605(data.input, {instancePath:instancePath+"/input",parentData:data,parentDataProperty:"input",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3605.errors : vErrors.concat(validate3605.errors);
errors = vErrors.length;
}
var valid0 = _errs11 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.pending_release !== undefined){
const _errs12 = errors;
if(!(validate3593(data.pending_release, {instancePath:instancePath+"/pending_release",parentData:data,parentDataProperty:"pending_release",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3593.errors : vErrors.concat(validate3593.errors);
errors = vErrors.length;
}
var valid0 = _errs12 === errors;
}
else {
var valid0 = true;
}
}
}
}
}
}
}
}
}
}
}
}
}
}
else {
validate3590.errors = [{}];
return false;
}
}
validate3590.errors = vErrors;
return errors === 0;
}
validate3590.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};

const schema985 = {"type":"object","additionalProperties":false,"properties":{"origin":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"operation":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"ordinal":{"$ref":"#/$defs/ActorResponse/$defs/T2"}},"required":["origin","operation","ordinal"]};

function validate3618(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3618.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(errors === 0){
if(data && typeof data == "object" && !Array.isArray(data)){
let missing0;
if((((data.origin === undefined) && (missing0 = "origin")) || ((data.operation === undefined) && (missing0 = "operation"))) || ((data.ordinal === undefined) && (missing0 = "ordinal"))){
validate3618.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(((key0 === "origin") || (key0 === "operation")) || (key0 === "ordinal"))){
validate3618.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.origin !== undefined){
const _errs2 = errors;
if(!(validate3505(data.origin, {instancePath:instancePath+"/origin",parentData:data,parentDataProperty:"origin",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3505.errors : vErrors.concat(validate3505.errors);
errors = vErrors.length;
}
var valid0 = _errs2 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.operation !== undefined){
const _errs3 = errors;
if(!(validate3505(data.operation, {instancePath:instancePath+"/operation",parentData:data,parentDataProperty:"operation",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3505.errors : vErrors.concat(validate3505.errors);
errors = vErrors.length;
}
var valid0 = _errs3 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.ordinal !== undefined){
const _errs4 = errors;
if(!(validate3508(data.ordinal, {instancePath:instancePath+"/ordinal",parentData:data,parentDataProperty:"ordinal",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3508.errors : vErrors.concat(validate3508.errors);
errors = vErrors.length;
}
var valid0 = _errs4 === errors;
}
else {
var valid0 = true;
}
}
}
}
}
}
else {
validate3618.errors = [{}];
return false;
}
}
validate3618.errors = vErrors;
return errors === 0;
}
validate3618.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};


function validate3504(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3504.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(errors === 0){
if(data && typeof data == "object" && !Array.isArray(data)){
let missing0;
if(((((((((((((((((data.actor === undefined) && (missing0 = "actor")) || ((data.pid === undefined) && (missing0 = "pid"))) || ((data.code === undefined) && (missing0 = "code"))) || ((data.activation === undefined) && (missing0 = "activation"))) || ((data.behavior === undefined) && (missing0 = "behavior"))) || ((data.control === undefined) && (missing0 = "control"))) || ((data.state === undefined) && (missing0 = "state"))) || ((data.table === undefined) && (missing0 = "table"))) || ((data.document === undefined) && (missing0 = "document"))) || ((data.inbox === undefined) && (missing0 = "inbox"))) || ((data.journal === undefined) && (missing0 = "journal"))) || ((data.outbox === undefined) && (missing0 = "outbox"))) || ((data.journal_group === undefined) && (missing0 = "journal_group"))) || ((data.progress === undefined) && (missing0 = "progress"))) || ((data.head_revision === undefined) && (missing0 = "head_revision"))) || ((data.policy_revision === undefined) && (missing0 = "policy_revision"))){
validate3504.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(func1.call(schema953.properties, key0))){
validate3504.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.actor !== undefined){
const _errs2 = errors;
if(!(validate3505(data.actor, {instancePath:instancePath+"/actor",parentData:data,parentDataProperty:"actor",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3505.errors : vErrors.concat(validate3505.errors);
errors = vErrors.length;
}
var valid0 = _errs2 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.pid !== undefined){
const _errs3 = errors;
if(!(validate3505(data.pid, {instancePath:instancePath+"/pid",parentData:data,parentDataProperty:"pid",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3505.errors : vErrors.concat(validate3505.errors);
errors = vErrors.length;
}
var valid0 = _errs3 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.code !== undefined){
const _errs4 = errors;
if(!(validate3508(data.code, {instancePath:instancePath+"/code",parentData:data,parentDataProperty:"code",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3508.errors : vErrors.concat(validate3508.errors);
errors = vErrors.length;
}
var valid0 = _errs4 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.activation !== undefined){
const _errs5 = errors;
if(!(validate3510(data.activation, {instancePath:instancePath+"/activation",parentData:data,parentDataProperty:"activation",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3510.errors : vErrors.concat(validate3510.errors);
errors = vErrors.length;
}
var valid0 = _errs5 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.behavior !== undefined){
const _errs6 = errors;
if(!(validate3505(data.behavior, {instancePath:instancePath+"/behavior",parentData:data,parentDataProperty:"behavior",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3505.errors : vErrors.concat(validate3505.errors);
errors = vErrors.length;
}
var valid0 = _errs6 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.control !== undefined){
const _errs7 = errors;
if(!(validate3518(data.control, {instancePath:instancePath+"/control",parentData:data,parentDataProperty:"control",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3518.errors : vErrors.concat(validate3518.errors);
errors = vErrors.length;
}
var valid0 = _errs7 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.state !== undefined){
const _errs8 = errors;
if(!(validate3518(data.state, {instancePath:instancePath+"/state",parentData:data,parentDataProperty:"state",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3518.errors : vErrors.concat(validate3518.errors);
errors = vErrors.length;
}
var valid0 = _errs8 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.table !== undefined){
const _errs9 = errors;
if(!(validate3518(data.table, {instancePath:instancePath+"/table",parentData:data,parentDataProperty:"table",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3518.errors : vErrors.concat(validate3518.errors);
errors = vErrors.length;
}
var valid0 = _errs9 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.document !== undefined){
const _errs10 = errors;
if(!(validate3534(data.document, {instancePath:instancePath+"/document",parentData:data,parentDataProperty:"document",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3534.errors : vErrors.concat(validate3534.errors);
errors = vErrors.length;
}
var valid0 = _errs10 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.inbox !== undefined){
const _errs11 = errors;
if(!(validate3542(data.inbox, {instancePath:instancePath+"/inbox",parentData:data,parentDataProperty:"inbox",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3542.errors : vErrors.concat(validate3542.errors);
errors = vErrors.length;
}
var valid0 = _errs11 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.journal !== undefined){
const _errs12 = errors;
if(!(validate3543(data.journal, {instancePath:instancePath+"/journal",parentData:data,parentDataProperty:"journal",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3543.errors : vErrors.concat(validate3543.errors);
errors = vErrors.length;
}
var valid0 = _errs12 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.outbox !== undefined){
const _errs13 = errors;
if(!(validate3542(data.outbox, {instancePath:instancePath+"/outbox",parentData:data,parentDataProperty:"outbox",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3542.errors : vErrors.concat(validate3542.errors);
errors = vErrors.length;
}
var valid0 = _errs13 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.journal_group !== undefined){
const _errs14 = errors;
if(!(validate3579(data.journal_group, {instancePath:instancePath+"/journal_group",parentData:data,parentDataProperty:"journal_group",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3579.errors : vErrors.concat(validate3579.errors);
errors = vErrors.length;
}
var valid0 = _errs14 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.progress !== undefined){
const _errs15 = errors;
if(!(validate3590(data.progress, {instancePath:instancePath+"/progress",parentData:data,parentDataProperty:"progress",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3590.errors : vErrors.concat(validate3590.errors);
errors = vErrors.length;
}
var valid0 = _errs15 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.head_revision !== undefined){
const _errs16 = errors;
if(!(validate3618(data.head_revision, {instancePath:instancePath+"/head_revision",parentData:data,parentDataProperty:"head_revision",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3618.errors : vErrors.concat(validate3618.errors);
errors = vErrors.length;
}
var valid0 = _errs16 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.policy_revision !== undefined){
const _errs17 = errors;
if(!(validate3505(data.policy_revision, {instancePath:instancePath+"/policy_revision",parentData:data,parentDataProperty:"policy_revision",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3505.errors : vErrors.concat(validate3505.errors);
errors = vErrors.length;
}
var valid0 = _errs17 === errors;
}
else {
var valid0 = true;
}
}
}
}
}
}
}
}
}
}
}
}
}
}
}
}
}
}
}
else {
validate3504.errors = [{}];
return false;
}
}
validate3504.errors = vErrors;
return errors === 0;
}
validate3504.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};
