// Generated; no runtime code generation or eval.
import lengthModule from "ajv/dist/runtime/ucs2length.js";
const ucs2length = lengthModule.default ?? lengthModule;
"use strict";
export const ActorRequest = validate3385;
const schema920 = {"type":"object","additionalProperties":false,"properties":{"definition":{"$ref":"#/$defs/ActorRequest/$defs/T1"},"control":{"$ref":"#/$defs/ActorRequest/$defs/T2"},"pid":{"$ref":"#/$defs/ActorRequest/$defs/T7"},"expected":{"$ref":"#/$defs/ActorRequest/$defs/T9"},"inbox_offset":{"$ref":"#/$defs/ActorRequest/$defs/T9"},"outbox_offset":{"$ref":"#/$defs/ActorRequest/$defs/T9"},"journal_group":{"$ref":"#/$defs/ActorRequest/$defs/T9"}},"required":["definition","control","pid","expected","inbox_offset","outbox_offset","journal_group"]};
const schema21 = {"type":"string","enum":["fec73f17f90c5c7204f8944743898dd58723ce4c7f934f967c142d13fdd27894"]};

function validate3386(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3386.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(typeof data !== "string"){
validate3386.errors = [{}];
return false;
}
if(!(data === "fec73f17f90c5c7204f8944743898dd58723ce4c7f934f967c142d13fdd27894")){
validate3386.errors = [{}];
return false;
}
validate3386.errors = vErrors;
return errors === 0;
}
validate3386.evaluated = {"dynamicProps":false,"dynamicItems":false};

const schema922 = {"oneOf":[{"type":"object","additionalProperties":false,"required":["exact"],"properties":{"exact":{"$ref":"#/$defs/ActorRequest/$defs/T3"}}},{"type":"object","additionalProperties":false,"required":["named"],"properties":{"named":{"$ref":"#/$defs/ActorRequest/$defs/T8"}}}]};
const schema923 = {"type":"object","additionalProperties":false,"properties":{"object":{"$ref":"#/$defs/ActorRequest/$defs/T4"},"revision":{"$ref":"#/$defs/ActorRequest/$defs/T7"},"digest":{"$ref":"#/$defs/ActorRequest/$defs/T7"}},"required":["object","revision","digest"]};
const schema924 = {"type":"object","additionalProperties":false,"properties":{"scope":{"$ref":"#/$defs/ActorRequest/$defs/T5"},"branch":{"$ref":"#/$defs/ActorRequest/$defs/T7"},"object":{"$ref":"#/$defs/ActorRequest/$defs/T7"}},"required":["scope","branch","object"]};
const schema925 = {"type":"object","additionalProperties":false,"properties":{"realm":{"$ref":"#/$defs/ActorRequest/$defs/T6"},"resource":{"$ref":"#/$defs/ActorRequest/$defs/T6"},"catalog":{"$ref":"#/$defs/ActorRequest/$defs/T7"}},"required":["realm","resource","catalog"]};
const schema22 = {"type":"integer","minimum":0,"maximum":9007199254740991};

function validate3392(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3392.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(!(((typeof data == "number") && (!(data % 1) && !isNaN(data))) && (isFinite(data)))){
validate3392.errors = [{}];
return false;
}
if(errors === 0){
if((typeof data == "number") && (isFinite(data))){
if(data > 9007199254740991 || isNaN(data)){
validate3392.errors = [{}];
return false;
}
else {
if(data < 0 || isNaN(data)){
validate3392.errors = [{}];
return false;
}
}
}
}
validate3392.errors = vErrors;
return errors === 0;
}
validate3392.evaluated = {"dynamicProps":false,"dynamicItems":false};

const schema927 = {"type":"string","maxLength":262144};
const func3 = ucs2length;

function validate3395(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3395.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(errors === 0){
if(typeof data === "string"){
if(func3(data) > 262144){
validate3395.errors = [{}];
return false;
}
}
else {
validate3395.errors = [{}];
return false;
}
}
validate3395.errors = vErrors;
return errors === 0;
}
validate3395.evaluated = {"dynamicProps":false,"dynamicItems":false};


function validate3391(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3391.evaluated;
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
validate3391.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(((key0 === "realm") || (key0 === "resource")) || (key0 === "catalog"))){
validate3391.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.realm !== undefined){
const _errs2 = errors;
if(!(validate3392(data.realm, {instancePath:instancePath+"/realm",parentData:data,parentDataProperty:"realm",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3392.errors : vErrors.concat(validate3392.errors);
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
if(!(validate3392(data.resource, {instancePath:instancePath+"/resource",parentData:data,parentDataProperty:"resource",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3392.errors : vErrors.concat(validate3392.errors);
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
if(!(validate3395(data.catalog, {instancePath:instancePath+"/catalog",parentData:data,parentDataProperty:"catalog",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3395.errors : vErrors.concat(validate3395.errors);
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
validate3391.errors = [{}];
return false;
}
}
validate3391.errors = vErrors;
return errors === 0;
}
validate3391.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};


function validate3390(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3390.evaluated;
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
validate3390.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(((key0 === "scope") || (key0 === "branch")) || (key0 === "object"))){
validate3390.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.scope !== undefined){
const _errs2 = errors;
if(!(validate3391(data.scope, {instancePath:instancePath+"/scope",parentData:data,parentDataProperty:"scope",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3391.errors : vErrors.concat(validate3391.errors);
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
if(!(validate3395(data.branch, {instancePath:instancePath+"/branch",parentData:data,parentDataProperty:"branch",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3395.errors : vErrors.concat(validate3395.errors);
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
if(!(validate3395(data.object, {instancePath:instancePath+"/object",parentData:data,parentDataProperty:"object",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3395.errors : vErrors.concat(validate3395.errors);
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
validate3390.errors = [{}];
return false;
}
}
validate3390.errors = vErrors;
return errors === 0;
}
validate3390.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};


function validate3389(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3389.evaluated;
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
validate3389.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(((key0 === "object") || (key0 === "revision")) || (key0 === "digest"))){
validate3389.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.object !== undefined){
const _errs2 = errors;
if(!(validate3390(data.object, {instancePath:instancePath+"/object",parentData:data,parentDataProperty:"object",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3390.errors : vErrors.concat(validate3390.errors);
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
if(!(validate3395(data.revision, {instancePath:instancePath+"/revision",parentData:data,parentDataProperty:"revision",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3395.errors : vErrors.concat(validate3395.errors);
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
if(!(validate3395(data.digest, {instancePath:instancePath+"/digest",parentData:data,parentDataProperty:"digest",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3395.errors : vErrors.concat(validate3395.errors);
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
validate3389.errors = [{}];
return false;
}
}
validate3389.errors = vErrors;
return errors === 0;
}
validate3389.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};

const schema928 = {"type":"object","additionalProperties":false,"properties":{"namespace":{"$ref":"#/$defs/ActorRequest/$defs/T6"},"name":{"$ref":"#/$defs/ActorRequest/$defs/T7"}},"required":["namespace","name"]};

function validate3404(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3404.evaluated;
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
validate3404.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!((key0 === "namespace") || (key0 === "name"))){
validate3404.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.namespace !== undefined){
const _errs2 = errors;
if(!(validate3392(data.namespace, {instancePath:instancePath+"/namespace",parentData:data,parentDataProperty:"namespace",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3392.errors : vErrors.concat(validate3392.errors);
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
if(!(validate3395(data.name, {instancePath:instancePath+"/name",parentData:data,parentDataProperty:"name",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3395.errors : vErrors.concat(validate3395.errors);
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
validate3404.errors = [{}];
return false;
}
}
validate3404.errors = vErrors;
return errors === 0;
}
validate3404.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};


function validate3388(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3388.evaluated;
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
if(!(validate3389(data.exact, {instancePath:instancePath+"/exact",parentData:data,parentDataProperty:"exact",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3389.errors : vErrors.concat(validate3389.errors);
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
if(!(validate3404(data.named, {instancePath:instancePath+"/named",parentData:data,parentDataProperty:"named",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3404.errors : vErrors.concat(validate3404.errors);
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
validate3388.errors = vErrors;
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
validate3388.errors = vErrors;
evaluated0.props = props0;
return errors === 0;
}
validate3388.evaluated = {"dynamicProps":true,"dynamicItems":false};

const schema929 = {"anyOf":[{"$ref":"#/$defs/ActorRequest/$defs/T7"},{"type":"null"}]};

function validate3410(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3410.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
const _errs0 = errors;
let valid0 = false;
const _errs1 = errors;
if(!(validate3395(data, {instancePath,parentData,parentDataProperty,rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3395.errors : vErrors.concat(validate3395.errors);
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
validate3410.errors = vErrors;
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
validate3410.errors = vErrors;
return errors === 0;
}
validate3410.evaluated = {"dynamicProps":false,"dynamicItems":false};


function validate3385(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3385.evaluated;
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
validate3385.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(((((((key0 === "definition") || (key0 === "control")) || (key0 === "pid")) || (key0 === "expected")) || (key0 === "inbox_offset")) || (key0 === "outbox_offset")) || (key0 === "journal_group"))){
validate3385.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.definition !== undefined){
const _errs2 = errors;
if(!(validate3386(data.definition, {instancePath:instancePath+"/definition",parentData:data,parentDataProperty:"definition",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3386.errors : vErrors.concat(validate3386.errors);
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
if(!(validate3388(data.control, {instancePath:instancePath+"/control",parentData:data,parentDataProperty:"control",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3388.errors : vErrors.concat(validate3388.errors);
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
if(!(validate3395(data.pid, {instancePath:instancePath+"/pid",parentData:data,parentDataProperty:"pid",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3395.errors : vErrors.concat(validate3395.errors);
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
if(!(validate3410(data.expected, {instancePath:instancePath+"/expected",parentData:data,parentDataProperty:"expected",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3410.errors : vErrors.concat(validate3410.errors);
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
if(!(validate3410(data.inbox_offset, {instancePath:instancePath+"/inbox_offset",parentData:data,parentDataProperty:"inbox_offset",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3410.errors : vErrors.concat(validate3410.errors);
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
if(!(validate3410(data.outbox_offset, {instancePath:instancePath+"/outbox_offset",parentData:data,parentDataProperty:"outbox_offset",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3410.errors : vErrors.concat(validate3410.errors);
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
if(!(validate3410(data.journal_group, {instancePath:instancePath+"/journal_group",parentData:data,parentDataProperty:"journal_group",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3410.errors : vErrors.concat(validate3410.errors);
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
validate3385.errors = [{}];
return false;
}
}
validate3385.errors = vErrors;
return errors === 0;
}
validate3385.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};

export const ActorResponse = validate3416;
const schema930 = {"type":"object","additionalProperties":false,"properties":{"actor":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"pid":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"code":{"$ref":"#/$defs/ActorResponse/$defs/T2"},"activation":{"$ref":"#/$defs/ActorResponse/$defs/T3"},"behavior":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"control":{"$ref":"#/$defs/ActorResponse/$defs/T5"},"state":{"$ref":"#/$defs/ActorResponse/$defs/T5"},"table":{"$ref":"#/$defs/ActorResponse/$defs/T5"},"document":{"$ref":"#/$defs/ActorResponse/$defs/T9"},"inbox":{"$ref":"#/$defs/ActorResponse/$defs/T12"},"journal":{"$ref":"#/$defs/ActorResponse/$defs/T13"},"outbox":{"$ref":"#/$defs/ActorResponse/$defs/T12"},"journal_group":{"$ref":"#/$defs/ActorResponse/$defs/T21"},"progress":{"$ref":"#/$defs/ActorResponse/$defs/T24"},"head_revision":{"$ref":"#/$defs/ActorResponse/$defs/T32"},"policy_revision":{"$ref":"#/$defs/ActorResponse/$defs/T1"}},"required":["actor","pid","code","activation","behavior","control","state","table","document","inbox","journal","outbox","journal_group","progress","head_revision","policy_revision"]};
const func1 = Object.prototype.hasOwnProperty;
const schema931 = {"type":"string","maxLength":262144};

function validate3417(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3417.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(errors === 0){
if(typeof data === "string"){
if(func3(data) > 262144){
validate3417.errors = [{}];
return false;
}
}
else {
validate3417.errors = [{}];
return false;
}
}
validate3417.errors = vErrors;
return errors === 0;
}
validate3417.evaluated = {"dynamicProps":false,"dynamicItems":false};

const schema24 = {"type":"integer","minimum":0,"maximum":4294967295};

function validate3420(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3420.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(!(((typeof data == "number") && (!(data % 1) && !isNaN(data))) && (isFinite(data)))){
validate3420.errors = [{}];
return false;
}
if(errors === 0){
if((typeof data == "number") && (isFinite(data))){
if(data > 4294967295 || isNaN(data)){
validate3420.errors = [{}];
return false;
}
else {
if(data < 0 || isNaN(data)){
validate3420.errors = [{}];
return false;
}
}
}
}
validate3420.errors = vErrors;
return errors === 0;
}
validate3420.evaluated = {"dynamicProps":false,"dynamicItems":false};

const schema933 = {"type":"object","additionalProperties":false,"properties":{"generation":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"lifecycle":{"$ref":"#/$defs/ActorResponse/$defs/T4"},"code":{"$ref":"#/$defs/ActorResponse/$defs/T2"},"position":{"$ref":"#/$defs/ActorResponse/$defs/T1"}},"required":["generation","lifecycle","code","position"]};
const schema71 = {"type":"string","enum":["running","terminated","expired"]};

function validate3424(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3424.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(typeof data !== "string"){
validate3424.errors = [{}];
return false;
}
if(!(((data === "running") || (data === "terminated")) || (data === "expired"))){
validate3424.errors = [{}];
return false;
}
validate3424.errors = vErrors;
return errors === 0;
}
validate3424.evaluated = {"dynamicProps":false,"dynamicItems":false};


function validate3422(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3422.evaluated;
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
validate3422.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!((((key0 === "generation") || (key0 === "lifecycle")) || (key0 === "code")) || (key0 === "position"))){
validate3422.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.generation !== undefined){
const _errs2 = errors;
if(!(validate3417(data.generation, {instancePath:instancePath+"/generation",parentData:data,parentDataProperty:"generation",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3417.errors : vErrors.concat(validate3417.errors);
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
if(!(validate3424(data.lifecycle, {instancePath:instancePath+"/lifecycle",parentData:data,parentDataProperty:"lifecycle",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3424.errors : vErrors.concat(validate3424.errors);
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
if(!(validate3420(data.code, {instancePath:instancePath+"/code",parentData:data,parentDataProperty:"code",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3420.errors : vErrors.concat(validate3420.errors);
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
if(!(validate3417(data.position, {instancePath:instancePath+"/position",parentData:data,parentDataProperty:"position",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3417.errors : vErrors.concat(validate3417.errors);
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
validate3422.errors = [{}];
return false;
}
}
validate3422.errors = vErrors;
return errors === 0;
}
validate3422.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};

const schema935 = {"type":"object","additionalProperties":false,"properties":{"object":{"$ref":"#/$defs/ActorResponse/$defs/T6"},"revision":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"digest":{"$ref":"#/$defs/ActorResponse/$defs/T1"}},"required":["object","revision","digest"]};
const schema936 = {"type":"object","additionalProperties":false,"properties":{"scope":{"$ref":"#/$defs/ActorResponse/$defs/T7"},"branch":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"object":{"$ref":"#/$defs/ActorResponse/$defs/T1"}},"required":["scope","branch","object"]};
const schema937 = {"type":"object","additionalProperties":false,"properties":{"realm":{"$ref":"#/$defs/ActorResponse/$defs/T8"},"resource":{"$ref":"#/$defs/ActorResponse/$defs/T8"},"catalog":{"$ref":"#/$defs/ActorResponse/$defs/T1"}},"required":["realm","resource","catalog"]};

function validate3433(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3433.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(!(((typeof data == "number") && (!(data % 1) && !isNaN(data))) && (isFinite(data)))){
validate3433.errors = [{}];
return false;
}
if(errors === 0){
if((typeof data == "number") && (isFinite(data))){
if(data > 9007199254740991 || isNaN(data)){
validate3433.errors = [{}];
return false;
}
else {
if(data < 0 || isNaN(data)){
validate3433.errors = [{}];
return false;
}
}
}
}
validate3433.errors = vErrors;
return errors === 0;
}
validate3433.evaluated = {"dynamicProps":false,"dynamicItems":false};


function validate3432(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3432.evaluated;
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
validate3432.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(((key0 === "realm") || (key0 === "resource")) || (key0 === "catalog"))){
validate3432.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.realm !== undefined){
const _errs2 = errors;
if(!(validate3433(data.realm, {instancePath:instancePath+"/realm",parentData:data,parentDataProperty:"realm",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3433.errors : vErrors.concat(validate3433.errors);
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
if(!(validate3433(data.resource, {instancePath:instancePath+"/resource",parentData:data,parentDataProperty:"resource",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3433.errors : vErrors.concat(validate3433.errors);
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
if(!(validate3417(data.catalog, {instancePath:instancePath+"/catalog",parentData:data,parentDataProperty:"catalog",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3417.errors : vErrors.concat(validate3417.errors);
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
validate3432.errors = [{}];
return false;
}
}
validate3432.errors = vErrors;
return errors === 0;
}
validate3432.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};


function validate3431(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3431.evaluated;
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
validate3431.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(((key0 === "scope") || (key0 === "branch")) || (key0 === "object"))){
validate3431.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.scope !== undefined){
const _errs2 = errors;
if(!(validate3432(data.scope, {instancePath:instancePath+"/scope",parentData:data,parentDataProperty:"scope",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3432.errors : vErrors.concat(validate3432.errors);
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
if(!(validate3417(data.branch, {instancePath:instancePath+"/branch",parentData:data,parentDataProperty:"branch",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3417.errors : vErrors.concat(validate3417.errors);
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
if(!(validate3417(data.object, {instancePath:instancePath+"/object",parentData:data,parentDataProperty:"object",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3417.errors : vErrors.concat(validate3417.errors);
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
validate3431.errors = [{}];
return false;
}
}
validate3431.errors = vErrors;
return errors === 0;
}
validate3431.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};


function validate3430(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3430.evaluated;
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
validate3430.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(((key0 === "object") || (key0 === "revision")) || (key0 === "digest"))){
validate3430.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.object !== undefined){
const _errs2 = errors;
if(!(validate3431(data.object, {instancePath:instancePath+"/object",parentData:data,parentDataProperty:"object",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3431.errors : vErrors.concat(validate3431.errors);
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
if(!(validate3417(data.revision, {instancePath:instancePath+"/revision",parentData:data,parentDataProperty:"revision",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3417.errors : vErrors.concat(validate3417.errors);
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
if(!(validate3417(data.digest, {instancePath:instancePath+"/digest",parentData:data,parentDataProperty:"digest",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3417.errors : vErrors.concat(validate3417.errors);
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
validate3430.errors = [{}];
return false;
}
}
validate3430.errors = vErrors;
return errors === 0;
}
validate3430.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};

const schema939 = {"anyOf":[{"$ref":"#/$defs/ActorResponse/$defs/T10"},{"type":"null"}]};
const schema940 = {"type":"object","additionalProperties":false,"properties":{"definition":{"$ref":"#/$defs/ActorResponse/$defs/T11"},"interpretation":{"$ref":"#/$defs/ActorResponse/$defs/T5"},"partition":{"$ref":"#/$defs/ActorResponse/$defs/T2"}},"required":["definition","interpretation","partition"]};

function validate3448(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3448.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(typeof data !== "string"){
validate3448.errors = [{}];
return false;
}
if(!(data === "fec73f17f90c5c7204f8944743898dd58723ce4c7f934f967c142d13fdd27894")){
validate3448.errors = [{}];
return false;
}
validate3448.errors = vErrors;
return errors === 0;
}
validate3448.evaluated = {"dynamicProps":false,"dynamicItems":false};


function validate3447(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3447.evaluated;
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
validate3447.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(((key0 === "definition") || (key0 === "interpretation")) || (key0 === "partition"))){
validate3447.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.definition !== undefined){
const _errs2 = errors;
if(!(validate3448(data.definition, {instancePath:instancePath+"/definition",parentData:data,parentDataProperty:"definition",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3448.errors : vErrors.concat(validate3448.errors);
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
if(!(validate3430(data.interpretation, {instancePath:instancePath+"/interpretation",parentData:data,parentDataProperty:"interpretation",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3430.errors : vErrors.concat(validate3430.errors);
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
if(!(validate3420(data.partition, {instancePath:instancePath+"/partition",parentData:data,parentDataProperty:"partition",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3420.errors : vErrors.concat(validate3420.errors);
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
validate3447.errors = [{}];
return false;
}
}
validate3447.errors = vErrors;
return errors === 0;
}
validate3447.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};


function validate3446(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3446.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
const _errs0 = errors;
let valid0 = false;
const _errs1 = errors;
if(!(validate3447(data, {instancePath,parentData,parentDataProperty,rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3447.errors : vErrors.concat(validate3447.errors);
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
validate3446.errors = vErrors;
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
validate3446.errors = vErrors;
evaluated0.props = props0;
return errors === 0;
}
validate3446.evaluated = {"dynamicProps":true,"dynamicItems":false};

const schema942 = {"type":"object","additionalProperties":false,"properties":{"cut":{"$ref":"#/$defs/ActorResponse/$defs/T13"},"scheduled":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"active":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"blocked":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"terminal":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"item":{"$ref":"#/$defs/ActorResponse/$defs/T15"}},"required":["cut","scheduled","active","blocked","terminal","item"]};
const schema943 = {"type":"object","additionalProperties":false,"properties":{"target":{"$ref":"#/$defs/ActorResponse/$defs/T10"},"accepted":{"$ref":"#/$defs/ActorResponse/$defs/T14"},"retained_from":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"next":{"$ref":"#/$defs/ActorResponse/$defs/T1"}},"required":["target","accepted","retained_from","next"]};
const schema944 = {"type":"object","additionalProperties":false,"properties":{"partition":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"next_lsn":{"$ref":"#/$defs/ActorResponse/$defs/T1"}},"required":["partition","next_lsn"]};

function validate3457(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3457.evaluated;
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
validate3457.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!((key0 === "partition") || (key0 === "next_lsn"))){
validate3457.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.partition !== undefined){
const _errs2 = errors;
if(!(validate3417(data.partition, {instancePath:instancePath+"/partition",parentData:data,parentDataProperty:"partition",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3417.errors : vErrors.concat(validate3417.errors);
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
if(!(validate3417(data.next_lsn, {instancePath:instancePath+"/next_lsn",parentData:data,parentDataProperty:"next_lsn",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3417.errors : vErrors.concat(validate3417.errors);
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
validate3457.errors = [{}];
return false;
}
}
validate3457.errors = vErrors;
return errors === 0;
}
validate3457.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};


function validate3455(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3455.evaluated;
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
validate3455.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!((((key0 === "target") || (key0 === "accepted")) || (key0 === "retained_from")) || (key0 === "next"))){
validate3455.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.target !== undefined){
const _errs2 = errors;
if(!(validate3447(data.target, {instancePath:instancePath+"/target",parentData:data,parentDataProperty:"target",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3447.errors : vErrors.concat(validate3447.errors);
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
if(!(validate3457(data.accepted, {instancePath:instancePath+"/accepted",parentData:data,parentDataProperty:"accepted",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3457.errors : vErrors.concat(validate3457.errors);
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
if(!(validate3417(data.retained_from, {instancePath:instancePath+"/retained_from",parentData:data,parentDataProperty:"retained_from",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3417.errors : vErrors.concat(validate3417.errors);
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
if(!(validate3417(data.next, {instancePath:instancePath+"/next",parentData:data,parentDataProperty:"next",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3417.errors : vErrors.concat(validate3417.errors);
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
validate3455.errors = [{}];
return false;
}
}
validate3455.errors = vErrors;
return errors === 0;
}
validate3455.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};

const schema945 = {"anyOf":[{"$ref":"#/$defs/ActorResponse/$defs/T16"},{"type":"null"}]};
const schema946 = {"type":"object","additionalProperties":false,"properties":{"offset":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"state":{"$ref":"#/$defs/ActorResponse/$defs/T17"},"visible_ms":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"attempts":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"lease_epoch":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"expires_ms":{"$ref":"#/$defs/ActorResponse/$defs/T18"},"blocked":{"$ref":"#/$defs/ActorResponse/$defs/T19"},"blocked_after_ms":{"$ref":"#/$defs/ActorResponse/$defs/T18"}},"required":["offset","state","visible_ms","attempts","lease_epoch","expires_ms","blocked","blocked_after_ms"]};
const schema947 = {"type":"string","enum":["available","acquired","acked","archived"]};

function validate3471(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3471.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(typeof data !== "string"){
validate3471.errors = [{}];
return false;
}
if(!((((data === "available") || (data === "acquired")) || (data === "acked")) || (data === "archived"))){
validate3471.errors = [{}];
return false;
}
validate3471.errors = vErrors;
return errors === 0;
}
validate3471.evaluated = {"dynamicProps":false,"dynamicItems":false};

const schema948 = {"anyOf":[{"$ref":"#/$defs/ActorResponse/$defs/T1"},{"type":"null"}]};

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
const _errs1 = errors;
if(!(validate3417(data, {instancePath,parentData,parentDataProperty,rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3417.errors : vErrors.concat(validate3417.errors);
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
return errors === 0;
}
validate3476.evaluated = {"dynamicProps":false,"dynamicItems":false};

const schema949 = {"oneOf":[{"type":"object","additionalProperties":false,"required":["none"],"properties":{"none":{"$ref":"#/$defs/ActorResponse/$defs/T20"}}},{"type":"object","additionalProperties":false,"required":["exhausted"],"properties":{"exhausted":{"$ref":"#/$defs/ActorResponse/$defs/T20"}}},{"type":"object","additionalProperties":false,"required":["dead_letter"],"properties":{"dead_letter":{"$ref":"#/$defs/ActorResponse/$defs/T5"}}}]};
const schema950 = {"type":"object","maxProperties":0};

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
if(errors === 0){
if(data && typeof data == "object" && !Array.isArray(data)){
if(Object.keys(data).length > 0){
validate3480.errors = [{}];
return false;
}
}
else {
validate3480.errors = [{}];
return false;
}
}
validate3480.errors = vErrors;
return errors === 0;
}
validate3480.evaluated = {"dynamicProps":false,"dynamicItems":false};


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
if(!(validate3480(data.none, {instancePath:instancePath+"/none",parentData:data,parentDataProperty:"none",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3480.errors : vErrors.concat(validate3480.errors);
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
if(!(validate3480(data.exhausted, {instancePath:instancePath+"/exhausted",parentData:data,parentDataProperty:"exhausted",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3480.errors : vErrors.concat(validate3480.errors);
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
if(!(validate3430(data.dead_letter, {instancePath:instancePath+"/dead_letter",parentData:data,parentDataProperty:"dead_letter",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3430.errors : vErrors.concat(validate3430.errors);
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
validate3479.errors = vErrors;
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
validate3479.errors = vErrors;
evaluated0.props = props0;
return errors === 0;
}
validate3479.evaluated = {"dynamicProps":true,"dynamicItems":false};


function validate3469(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3469.evaluated;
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
validate3469.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!((((((((key0 === "offset") || (key0 === "state")) || (key0 === "visible_ms")) || (key0 === "attempts")) || (key0 === "lease_epoch")) || (key0 === "expires_ms")) || (key0 === "blocked")) || (key0 === "blocked_after_ms"))){
validate3469.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.offset !== undefined){
const _errs2 = errors;
if(!(validate3417(data.offset, {instancePath:instancePath+"/offset",parentData:data,parentDataProperty:"offset",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3417.errors : vErrors.concat(validate3417.errors);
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
if(!(validate3471(data.state, {instancePath:instancePath+"/state",parentData:data,parentDataProperty:"state",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3471.errors : vErrors.concat(validate3471.errors);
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
if(!(validate3417(data.visible_ms, {instancePath:instancePath+"/visible_ms",parentData:data,parentDataProperty:"visible_ms",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3417.errors : vErrors.concat(validate3417.errors);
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
if(!(validate3417(data.attempts, {instancePath:instancePath+"/attempts",parentData:data,parentDataProperty:"attempts",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3417.errors : vErrors.concat(validate3417.errors);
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
if(!(validate3417(data.lease_epoch, {instancePath:instancePath+"/lease_epoch",parentData:data,parentDataProperty:"lease_epoch",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3417.errors : vErrors.concat(validate3417.errors);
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
if(!(validate3476(data.expires_ms, {instancePath:instancePath+"/expires_ms",parentData:data,parentDataProperty:"expires_ms",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3476.errors : vErrors.concat(validate3476.errors);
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
if(!(validate3479(data.blocked, {instancePath:instancePath+"/blocked",parentData:data,parentDataProperty:"blocked",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3479.errors : vErrors.concat(validate3479.errors);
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
if(!(validate3476(data.blocked_after_ms, {instancePath:instancePath+"/blocked_after_ms",parentData:data,parentDataProperty:"blocked_after_ms",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3476.errors : vErrors.concat(validate3476.errors);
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
validate3469.errors = [{}];
return false;
}
}
validate3469.errors = vErrors;
return errors === 0;
}
validate3469.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};


function validate3468(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3468.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
const _errs0 = errors;
let valid0 = false;
const _errs1 = errors;
if(!(validate3469(data, {instancePath,parentData,parentDataProperty,rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3469.errors : vErrors.concat(validate3469.errors);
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
validate3468.errors = vErrors;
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
validate3468.errors = vErrors;
evaluated0.props = props0;
return errors === 0;
}
validate3468.evaluated = {"dynamicProps":true,"dynamicItems":false};


function validate3454(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3454.evaluated;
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
validate3454.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!((((((key0 === "cut") || (key0 === "scheduled")) || (key0 === "active")) || (key0 === "blocked")) || (key0 === "terminal")) || (key0 === "item"))){
validate3454.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.cut !== undefined){
const _errs2 = errors;
if(!(validate3455(data.cut, {instancePath:instancePath+"/cut",parentData:data,parentDataProperty:"cut",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3455.errors : vErrors.concat(validate3455.errors);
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
if(!(validate3417(data.scheduled, {instancePath:instancePath+"/scheduled",parentData:data,parentDataProperty:"scheduled",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3417.errors : vErrors.concat(validate3417.errors);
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
if(!(validate3417(data.active, {instancePath:instancePath+"/active",parentData:data,parentDataProperty:"active",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3417.errors : vErrors.concat(validate3417.errors);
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
if(!(validate3417(data.blocked, {instancePath:instancePath+"/blocked",parentData:data,parentDataProperty:"blocked",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3417.errors : vErrors.concat(validate3417.errors);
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
if(!(validate3417(data.terminal, {instancePath:instancePath+"/terminal",parentData:data,parentDataProperty:"terminal",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3417.errors : vErrors.concat(validate3417.errors);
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
if(!(validate3468(data.item, {instancePath:instancePath+"/item",parentData:data,parentDataProperty:"item",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3468.errors : vErrors.concat(validate3468.errors);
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
validate3454.errors = [{}];
return false;
}
}
validate3454.errors = vErrors;
return errors === 0;
}
validate3454.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};

const schema951 = {"anyOf":[{"$ref":"#/$defs/ActorResponse/$defs/T22"},{"type":"null"}]};
const schema952 = {"type":"object","additionalProperties":false,"properties":{"target":{"$ref":"#/$defs/ActorResponse/$defs/T10"},"group":{"$ref":"#/$defs/ActorResponse/$defs/T23"},"next":{"$ref":"#/$defs/ActorResponse/$defs/T1"}},"required":["target","group","next"]};
const schema953 = {"type":"object","additionalProperties":false,"properties":{"id":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"generation":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"principal":{"$ref":"#/$defs/ActorResponse/$defs/T1"}},"required":["id","generation","principal"]};

function validate3494(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3494.evaluated;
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
validate3494.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(((key0 === "id") || (key0 === "generation")) || (key0 === "principal"))){
validate3494.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.id !== undefined){
const _errs2 = errors;
if(!(validate3417(data.id, {instancePath:instancePath+"/id",parentData:data,parentDataProperty:"id",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3417.errors : vErrors.concat(validate3417.errors);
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
if(!(validate3417(data.generation, {instancePath:instancePath+"/generation",parentData:data,parentDataProperty:"generation",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3417.errors : vErrors.concat(validate3417.errors);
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
if(!(validate3417(data.principal, {instancePath:instancePath+"/principal",parentData:data,parentDataProperty:"principal",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3417.errors : vErrors.concat(validate3417.errors);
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
validate3494.errors = [{}];
return false;
}
}
validate3494.errors = vErrors;
return errors === 0;
}
validate3494.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};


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
if((((data.target === undefined) && (missing0 = "target")) || ((data.group === undefined) && (missing0 = "group"))) || ((data.next === undefined) && (missing0 = "next"))){
validate3492.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(((key0 === "target") || (key0 === "group")) || (key0 === "next"))){
validate3492.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.target !== undefined){
const _errs2 = errors;
if(!(validate3447(data.target, {instancePath:instancePath+"/target",parentData:data,parentDataProperty:"target",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3447.errors : vErrors.concat(validate3447.errors);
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
if(!(validate3494(data.group, {instancePath:instancePath+"/group",parentData:data,parentDataProperty:"group",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3494.errors : vErrors.concat(validate3494.errors);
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
if(!(validate3417(data.next, {instancePath:instancePath+"/next",parentData:data,parentDataProperty:"next",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3417.errors : vErrors.concat(validate3417.errors);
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
validate3492.errors = [{}];
return false;
}
}
validate3492.errors = vErrors;
return errors === 0;
}
validate3492.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};


function validate3491(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3491.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
const _errs0 = errors;
let valid0 = false;
const _errs1 = errors;
if(!(validate3492(data, {instancePath,parentData,parentDataProperty,rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3492.errors : vErrors.concat(validate3492.errors);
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
validate3491.errors = vErrors;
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
validate3491.errors = vErrors;
evaluated0.props = props0;
return errors === 0;
}
validate3491.evaluated = {"dynamicProps":true,"dynamicItems":false};

const schema954 = {"type":"object","additionalProperties":false,"properties":{"next_turn":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"completed":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"initialized":{"$ref":"#/$defs/ActorResponse/$defs/T25"},"blocked":{"$ref":"#/$defs/ActorResponse/$defs/T25"},"retired":{"$ref":"#/$defs/ActorResponse/$defs/T25"},"failure":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"retries":{"$ref":"#/$defs/ActorResponse/$defs/T26"},"phase":{"$ref":"#/$defs/ActorResponse/$defs/T27"},"claim_turn":{"$ref":"#/$defs/ActorResponse/$defs/T18"},"input":{"$ref":"#/$defs/ActorResponse/$defs/T29"},"pending_release":{"$ref":"#/$defs/ActorResponse/$defs/T25"}},"required":["next_turn","completed","initialized","blocked","retired","failure","retries","phase","claim_turn","input","pending_release"]};
const schema955 = {"type":"boolean"};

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
if(typeof data !== "boolean"){
validate3505.errors = [{}];
return false;
}
validate3505.errors = vErrors;
return errors === 0;
}
validate3505.evaluated = {"dynamicProps":false,"dynamicItems":false};

const schema58 = {"type":"integer","minimum":0,"maximum":255};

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
if(!(((typeof data == "number") && (!(data % 1) && !isNaN(data))) && (isFinite(data)))){
validate3510.errors = [{}];
return false;
}
if(errors === 0){
if((typeof data == "number") && (isFinite(data))){
if(data > 255 || isNaN(data)){
validate3510.errors = [{}];
return false;
}
else {
if(data < 0 || isNaN(data)){
validate3510.errors = [{}];
return false;
}
}
}
}
validate3510.errors = vErrors;
return errors === 0;
}
validate3510.evaluated = {"dynamicProps":false,"dynamicItems":false};

const schema957 = {"anyOf":[{"$ref":"#/$defs/ActorResponse/$defs/T28"},{"type":"null"}]};
const schema958 = {"type":"string","enum":["beginning","claiming","reading","acquiring","handling","dispatched","staging","executing","committing","aborting","recovering"]};

function validate3513(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3513.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(typeof data !== "string"){
validate3513.errors = [{}];
return false;
}
if(!(((((((((((data === "beginning") || (data === "claiming")) || (data === "reading")) || (data === "acquiring")) || (data === "handling")) || (data === "dispatched")) || (data === "staging")) || (data === "executing")) || (data === "committing")) || (data === "aborting")) || (data === "recovering"))){
validate3513.errors = [{}];
return false;
}
validate3513.errors = vErrors;
return errors === 0;
}
validate3513.evaluated = {"dynamicProps":false,"dynamicItems":false};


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
const _errs0 = errors;
let valid0 = false;
const _errs1 = errors;
if(!(validate3513(data, {instancePath,parentData,parentDataProperty,rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3513.errors : vErrors.concat(validate3513.errors);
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
validate3512.errors = vErrors;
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
validate3512.errors = vErrors;
return errors === 0;
}
validate3512.evaluated = {"dynamicProps":false,"dynamicItems":false};

const schema959 = {"anyOf":[{"$ref":"#/$defs/ActorResponse/$defs/T30"},{"type":"null"}]};
const schema960 = {"type":"object","additionalProperties":false,"properties":{"target":{"$ref":"#/$defs/ActorResponse/$defs/T10"},"operation":{"$ref":"#/$defs/ActorResponse/$defs/T31"},"ordinal":{"$ref":"#/$defs/ActorResponse/$defs/T2"}},"required":["target","operation","ordinal"]};
const schema961 = {"type":"object","additionalProperties":false,"properties":{"scope":{"$ref":"#/$defs/ActorResponse/$defs/T7"},"principal":{"$ref":"#/$defs/ActorResponse/$defs/T8"},"operation":{"$ref":"#/$defs/ActorResponse/$defs/T1"}},"required":["scope","principal","operation"]};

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
if((((data.scope === undefined) && (missing0 = "scope")) || ((data.principal === undefined) && (missing0 = "principal"))) || ((data.operation === undefined) && (missing0 = "operation"))){
validate3520.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(((key0 === "scope") || (key0 === "principal")) || (key0 === "operation"))){
validate3520.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.scope !== undefined){
const _errs2 = errors;
if(!(validate3432(data.scope, {instancePath:instancePath+"/scope",parentData:data,parentDataProperty:"scope",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3432.errors : vErrors.concat(validate3432.errors);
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
if(!(validate3433(data.principal, {instancePath:instancePath+"/principal",parentData:data,parentDataProperty:"principal",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3433.errors : vErrors.concat(validate3433.errors);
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
if(!(validate3417(data.operation, {instancePath:instancePath+"/operation",parentData:data,parentDataProperty:"operation",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3417.errors : vErrors.concat(validate3417.errors);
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
if((((data.target === undefined) && (missing0 = "target")) || ((data.operation === undefined) && (missing0 = "operation"))) || ((data.ordinal === undefined) && (missing0 = "ordinal"))){
validate3518.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(((key0 === "target") || (key0 === "operation")) || (key0 === "ordinal"))){
validate3518.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.target !== undefined){
const _errs2 = errors;
if(!(validate3447(data.target, {instancePath:instancePath+"/target",parentData:data,parentDataProperty:"target",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3447.errors : vErrors.concat(validate3447.errors);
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
if(!(validate3520(data.operation, {instancePath:instancePath+"/operation",parentData:data,parentDataProperty:"operation",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3520.errors : vErrors.concat(validate3520.errors);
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
if(!(validate3420(data.ordinal, {instancePath:instancePath+"/ordinal",parentData:data,parentDataProperty:"ordinal",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3420.errors : vErrors.concat(validate3420.errors);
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


function validate3517(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3517.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
const _errs0 = errors;
let valid0 = false;
const _errs1 = errors;
if(!(validate3518(data, {instancePath,parentData,parentDataProperty,rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3518.errors : vErrors.concat(validate3518.errors);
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
validate3517.errors = vErrors;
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
validate3517.errors = vErrors;
evaluated0.props = props0;
return errors === 0;
}
validate3517.evaluated = {"dynamicProps":true,"dynamicItems":false};


function validate3502(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3502.evaluated;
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
validate3502.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(func1.call(schema954.properties, key0))){
validate3502.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.next_turn !== undefined){
const _errs2 = errors;
if(!(validate3417(data.next_turn, {instancePath:instancePath+"/next_turn",parentData:data,parentDataProperty:"next_turn",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3417.errors : vErrors.concat(validate3417.errors);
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
if(!(validate3417(data.completed, {instancePath:instancePath+"/completed",parentData:data,parentDataProperty:"completed",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3417.errors : vErrors.concat(validate3417.errors);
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
if(!(validate3505(data.initialized, {instancePath:instancePath+"/initialized",parentData:data,parentDataProperty:"initialized",rootData,dynamicAnchors}))){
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
if(data.retired !== undefined){
const _errs6 = errors;
if(!(validate3505(data.retired, {instancePath:instancePath+"/retired",parentData:data,parentDataProperty:"retired",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3505.errors : vErrors.concat(validate3505.errors);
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
if(!(validate3417(data.failure, {instancePath:instancePath+"/failure",parentData:data,parentDataProperty:"failure",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3417.errors : vErrors.concat(validate3417.errors);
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
if(!(validate3510(data.retries, {instancePath:instancePath+"/retries",parentData:data,parentDataProperty:"retries",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3510.errors : vErrors.concat(validate3510.errors);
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
if(!(validate3512(data.phase, {instancePath:instancePath+"/phase",parentData:data,parentDataProperty:"phase",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3512.errors : vErrors.concat(validate3512.errors);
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
if(!(validate3476(data.claim_turn, {instancePath:instancePath+"/claim_turn",parentData:data,parentDataProperty:"claim_turn",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3476.errors : vErrors.concat(validate3476.errors);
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
if(!(validate3517(data.input, {instancePath:instancePath+"/input",parentData:data,parentDataProperty:"input",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3517.errors : vErrors.concat(validate3517.errors);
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
if(!(validate3505(data.pending_release, {instancePath:instancePath+"/pending_release",parentData:data,parentDataProperty:"pending_release",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3505.errors : vErrors.concat(validate3505.errors);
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
validate3502.errors = [{}];
return false;
}
}
validate3502.errors = vErrors;
return errors === 0;
}
validate3502.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};

const schema962 = {"type":"object","additionalProperties":false,"properties":{"origin":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"operation":{"$ref":"#/$defs/ActorResponse/$defs/T1"},"ordinal":{"$ref":"#/$defs/ActorResponse/$defs/T2"}},"required":["origin","operation","ordinal"]};

function validate3530(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3530.evaluated;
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
validate3530.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(((key0 === "origin") || (key0 === "operation")) || (key0 === "ordinal"))){
validate3530.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.origin !== undefined){
const _errs2 = errors;
if(!(validate3417(data.origin, {instancePath:instancePath+"/origin",parentData:data,parentDataProperty:"origin",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3417.errors : vErrors.concat(validate3417.errors);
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
if(!(validate3417(data.operation, {instancePath:instancePath+"/operation",parentData:data,parentDataProperty:"operation",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3417.errors : vErrors.concat(validate3417.errors);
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
if(!(validate3420(data.ordinal, {instancePath:instancePath+"/ordinal",parentData:data,parentDataProperty:"ordinal",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3420.errors : vErrors.concat(validate3420.errors);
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
validate3530.errors = [{}];
return false;
}
}
validate3530.errors = vErrors;
return errors === 0;
}
validate3530.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};


function validate3416(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3416.evaluated;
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
validate3416.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(func1.call(schema930.properties, key0))){
validate3416.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.actor !== undefined){
const _errs2 = errors;
if(!(validate3417(data.actor, {instancePath:instancePath+"/actor",parentData:data,parentDataProperty:"actor",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3417.errors : vErrors.concat(validate3417.errors);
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
if(!(validate3417(data.pid, {instancePath:instancePath+"/pid",parentData:data,parentDataProperty:"pid",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3417.errors : vErrors.concat(validate3417.errors);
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
if(!(validate3420(data.code, {instancePath:instancePath+"/code",parentData:data,parentDataProperty:"code",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3420.errors : vErrors.concat(validate3420.errors);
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
if(!(validate3422(data.activation, {instancePath:instancePath+"/activation",parentData:data,parentDataProperty:"activation",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3422.errors : vErrors.concat(validate3422.errors);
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
if(!(validate3417(data.behavior, {instancePath:instancePath+"/behavior",parentData:data,parentDataProperty:"behavior",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3417.errors : vErrors.concat(validate3417.errors);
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
if(!(validate3430(data.control, {instancePath:instancePath+"/control",parentData:data,parentDataProperty:"control",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3430.errors : vErrors.concat(validate3430.errors);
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
if(!(validate3430(data.state, {instancePath:instancePath+"/state",parentData:data,parentDataProperty:"state",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3430.errors : vErrors.concat(validate3430.errors);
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
if(!(validate3430(data.table, {instancePath:instancePath+"/table",parentData:data,parentDataProperty:"table",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3430.errors : vErrors.concat(validate3430.errors);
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
if(!(validate3446(data.document, {instancePath:instancePath+"/document",parentData:data,parentDataProperty:"document",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3446.errors : vErrors.concat(validate3446.errors);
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
if(!(validate3454(data.inbox, {instancePath:instancePath+"/inbox",parentData:data,parentDataProperty:"inbox",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3454.errors : vErrors.concat(validate3454.errors);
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
if(!(validate3455(data.journal, {instancePath:instancePath+"/journal",parentData:data,parentDataProperty:"journal",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3455.errors : vErrors.concat(validate3455.errors);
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
if(!(validate3454(data.outbox, {instancePath:instancePath+"/outbox",parentData:data,parentDataProperty:"outbox",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3454.errors : vErrors.concat(validate3454.errors);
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
if(!(validate3491(data.journal_group, {instancePath:instancePath+"/journal_group",parentData:data,parentDataProperty:"journal_group",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3491.errors : vErrors.concat(validate3491.errors);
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
if(!(validate3502(data.progress, {instancePath:instancePath+"/progress",parentData:data,parentDataProperty:"progress",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3502.errors : vErrors.concat(validate3502.errors);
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
if(!(validate3530(data.head_revision, {instancePath:instancePath+"/head_revision",parentData:data,parentDataProperty:"head_revision",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3530.errors : vErrors.concat(validate3530.errors);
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
if(!(validate3417(data.policy_revision, {instancePath:instancePath+"/policy_revision",parentData:data,parentDataProperty:"policy_revision",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3417.errors : vErrors.concat(validate3417.errors);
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
validate3416.errors = [{}];
return false;
}
}
validate3416.errors = vErrors;
return errors === 0;
}
validate3416.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};

export const CaptureRequest = validate3536;
const schema963 = {"type":"object","additionalProperties":false,"properties":{"definition":{"$ref":"#/$defs/CaptureRequest/$defs/T1"},"pid":{"$ref":"#/$defs/CaptureRequest/$defs/T2"},"state":{"$ref":"#/$defs/CaptureRequest/$defs/T3"},"capture_id":{"$ref":"#/$defs/CaptureRequest/$defs/T2"},"expected":{"$ref":"#/$defs/CaptureRequest/$defs/T9"}},"required":["definition","pid","state","capture_id","expected"]};

function validate3537(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3537.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(typeof data !== "string"){
validate3537.errors = [{}];
return false;
}
if(!(data === "fec73f17f90c5c7204f8944743898dd58723ce4c7f934f967c142d13fdd27894")){
validate3537.errors = [{}];
return false;
}
validate3537.errors = vErrors;
return errors === 0;
}
validate3537.evaluated = {"dynamicProps":false,"dynamicItems":false};

const schema965 = {"type":"string","maxLength":262144};

function validate3539(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3539.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(errors === 0){
if(typeof data === "string"){
if(func3(data) > 262144){
validate3539.errors = [{}];
return false;
}
}
else {
validate3539.errors = [{}];
return false;
}
}
validate3539.errors = vErrors;
return errors === 0;
}
validate3539.evaluated = {"dynamicProps":false,"dynamicItems":false};

const schema966 = {"oneOf":[{"type":"object","additionalProperties":false,"required":["exact"],"properties":{"exact":{"$ref":"#/$defs/CaptureRequest/$defs/T4"}}},{"type":"object","additionalProperties":false,"required":["named"],"properties":{"named":{"$ref":"#/$defs/CaptureRequest/$defs/T8"}}}]};
const schema967 = {"type":"object","additionalProperties":false,"properties":{"object":{"$ref":"#/$defs/CaptureRequest/$defs/T5"},"revision":{"$ref":"#/$defs/CaptureRequest/$defs/T2"},"digest":{"$ref":"#/$defs/CaptureRequest/$defs/T2"}},"required":["object","revision","digest"]};
const schema968 = {"type":"object","additionalProperties":false,"properties":{"scope":{"$ref":"#/$defs/CaptureRequest/$defs/T6"},"branch":{"$ref":"#/$defs/CaptureRequest/$defs/T2"},"object":{"$ref":"#/$defs/CaptureRequest/$defs/T2"}},"required":["scope","branch","object"]};
const schema969 = {"type":"object","additionalProperties":false,"properties":{"realm":{"$ref":"#/$defs/CaptureRequest/$defs/T7"},"resource":{"$ref":"#/$defs/CaptureRequest/$defs/T7"},"catalog":{"$ref":"#/$defs/CaptureRequest/$defs/T2"}},"required":["realm","resource","catalog"]};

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
if(!(((typeof data == "number") && (!(data % 1) && !isNaN(data))) && (isFinite(data)))){
validate3545.errors = [{}];
return false;
}
if(errors === 0){
if((typeof data == "number") && (isFinite(data))){
if(data > 9007199254740991 || isNaN(data)){
validate3545.errors = [{}];
return false;
}
else {
if(data < 0 || isNaN(data)){
validate3545.errors = [{}];
return false;
}
}
}
}
validate3545.errors = vErrors;
return errors === 0;
}
validate3545.evaluated = {"dynamicProps":false,"dynamicItems":false};


function validate3544(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3544.evaluated;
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
validate3544.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(((key0 === "realm") || (key0 === "resource")) || (key0 === "catalog"))){
validate3544.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.realm !== undefined){
const _errs2 = errors;
if(!(validate3545(data.realm, {instancePath:instancePath+"/realm",parentData:data,parentDataProperty:"realm",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3545.errors : vErrors.concat(validate3545.errors);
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
if(!(validate3545(data.resource, {instancePath:instancePath+"/resource",parentData:data,parentDataProperty:"resource",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3545.errors : vErrors.concat(validate3545.errors);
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
if(!(validate3539(data.catalog, {instancePath:instancePath+"/catalog",parentData:data,parentDataProperty:"catalog",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3539.errors : vErrors.concat(validate3539.errors);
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
validate3544.errors = [{}];
return false;
}
}
validate3544.errors = vErrors;
return errors === 0;
}
validate3544.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};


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
if((((data.scope === undefined) && (missing0 = "scope")) || ((data.branch === undefined) && (missing0 = "branch"))) || ((data.object === undefined) && (missing0 = "object"))){
validate3543.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(((key0 === "scope") || (key0 === "branch")) || (key0 === "object"))){
validate3543.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.scope !== undefined){
const _errs2 = errors;
if(!(validate3544(data.scope, {instancePath:instancePath+"/scope",parentData:data,parentDataProperty:"scope",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3544.errors : vErrors.concat(validate3544.errors);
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
if(!(validate3539(data.branch, {instancePath:instancePath+"/branch",parentData:data,parentDataProperty:"branch",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3539.errors : vErrors.concat(validate3539.errors);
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
if(!(validate3539(data.object, {instancePath:instancePath+"/object",parentData:data,parentDataProperty:"object",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3539.errors : vErrors.concat(validate3539.errors);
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
validate3543.errors = [{}];
return false;
}
}
validate3543.errors = vErrors;
return errors === 0;
}
validate3543.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};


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
if((((data.object === undefined) && (missing0 = "object")) || ((data.revision === undefined) && (missing0 = "revision"))) || ((data.digest === undefined) && (missing0 = "digest"))){
validate3542.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(((key0 === "object") || (key0 === "revision")) || (key0 === "digest"))){
validate3542.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.object !== undefined){
const _errs2 = errors;
if(!(validate3543(data.object, {instancePath:instancePath+"/object",parentData:data,parentDataProperty:"object",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3543.errors : vErrors.concat(validate3543.errors);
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
if(!(validate3539(data.revision, {instancePath:instancePath+"/revision",parentData:data,parentDataProperty:"revision",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3539.errors : vErrors.concat(validate3539.errors);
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
if(!(validate3539(data.digest, {instancePath:instancePath+"/digest",parentData:data,parentDataProperty:"digest",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3539.errors : vErrors.concat(validate3539.errors);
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
validate3542.errors = [{}];
return false;
}
}
validate3542.errors = vErrors;
return errors === 0;
}
validate3542.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};

const schema971 = {"type":"object","additionalProperties":false,"properties":{"namespace":{"$ref":"#/$defs/CaptureRequest/$defs/T7"},"name":{"$ref":"#/$defs/CaptureRequest/$defs/T2"}},"required":["namespace","name"]};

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
if(errors === 0){
if(data && typeof data == "object" && !Array.isArray(data)){
let missing0;
if(((data.namespace === undefined) && (missing0 = "namespace")) || ((data.name === undefined) && (missing0 = "name"))){
validate3556.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!((key0 === "namespace") || (key0 === "name"))){
validate3556.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.namespace !== undefined){
const _errs2 = errors;
if(!(validate3545(data.namespace, {instancePath:instancePath+"/namespace",parentData:data,parentDataProperty:"namespace",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3545.errors : vErrors.concat(validate3545.errors);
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
if(!(validate3539(data.name, {instancePath:instancePath+"/name",parentData:data,parentDataProperty:"name",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3539.errors : vErrors.concat(validate3539.errors);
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
validate3556.errors = [{}];
return false;
}
}
validate3556.errors = vErrors;
return errors === 0;
}
validate3556.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};


function validate3541(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3541.evaluated;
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
if(!(validate3542(data.exact, {instancePath:instancePath+"/exact",parentData:data,parentDataProperty:"exact",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3542.errors : vErrors.concat(validate3542.errors);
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
if(!(validate3556(data.named, {instancePath:instancePath+"/named",parentData:data,parentDataProperty:"named",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3556.errors : vErrors.concat(validate3556.errors);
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
validate3541.errors = vErrors;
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
validate3541.errors = vErrors;
evaluated0.props = props0;
return errors === 0;
}
validate3541.evaluated = {"dynamicProps":true,"dynamicItems":false};

const schema972 = {"anyOf":[{"$ref":"#/$defs/CaptureRequest/$defs/T2"},{"type":"null"}]};

function validate3562(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3562.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
const _errs0 = errors;
let valid0 = false;
const _errs1 = errors;
if(!(validate3539(data, {instancePath,parentData,parentDataProperty,rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3539.errors : vErrors.concat(validate3539.errors);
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
validate3562.errors = vErrors;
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
validate3562.errors = vErrors;
return errors === 0;
}
validate3562.evaluated = {"dynamicProps":false,"dynamicItems":false};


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
if(errors === 0){
if(data && typeof data == "object" && !Array.isArray(data)){
let missing0;
if((((((data.definition === undefined) && (missing0 = "definition")) || ((data.pid === undefined) && (missing0 = "pid"))) || ((data.state === undefined) && (missing0 = "state"))) || ((data.capture_id === undefined) && (missing0 = "capture_id"))) || ((data.expected === undefined) && (missing0 = "expected"))){
validate3536.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(((((key0 === "definition") || (key0 === "pid")) || (key0 === "state")) || (key0 === "capture_id")) || (key0 === "expected"))){
validate3536.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.definition !== undefined){
const _errs2 = errors;
if(!(validate3537(data.definition, {instancePath:instancePath+"/definition",parentData:data,parentDataProperty:"definition",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3537.errors : vErrors.concat(validate3537.errors);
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
if(!(validate3539(data.pid, {instancePath:instancePath+"/pid",parentData:data,parentDataProperty:"pid",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3539.errors : vErrors.concat(validate3539.errors);
errors = vErrors.length;
}
var valid0 = _errs3 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.state !== undefined){
const _errs4 = errors;
if(!(validate3541(data.state, {instancePath:instancePath+"/state",parentData:data,parentDataProperty:"state",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3541.errors : vErrors.concat(validate3541.errors);
errors = vErrors.length;
}
var valid0 = _errs4 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.capture_id !== undefined){
const _errs5 = errors;
if(!(validate3539(data.capture_id, {instancePath:instancePath+"/capture_id",parentData:data,parentDataProperty:"capture_id",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3539.errors : vErrors.concat(validate3539.errors);
errors = vErrors.length;
}
var valid0 = _errs5 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.expected !== undefined){
const _errs6 = errors;
if(!(validate3562(data.expected, {instancePath:instancePath+"/expected",parentData:data,parentDataProperty:"expected",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3562.errors : vErrors.concat(validate3562.errors);
errors = vErrors.length;
}
var valid0 = _errs6 === errors;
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
else {
validate3536.errors = [{}];
return false;
}
}
validate3536.errors = vErrors;
return errors === 0;
}
validate3536.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};

export const CaptureResponse = validate3565;
const schema973 = {"type":"object","additionalProperties":false,"properties":{"observation":{"$ref":"#/$defs/CaptureResponse/$defs/T1"},"protocol_status":{"$ref":"#/$defs/CaptureResponse/$defs/T12"}},"required":["observation","protocol_status"]};
const schema974 = {"type":"object","additionalProperties":false,"properties":{"declaration":{"$ref":"#/$defs/CaptureResponse/$defs/T2"},"capture_id":{"$ref":"#/$defs/CaptureResponse/$defs/T2"},"pid":{"$ref":"#/$defs/CaptureResponse/$defs/T2"},"protocol":{"$ref":"#/$defs/CaptureResponse/$defs/T3"},"phase":{"$ref":"#/$defs/CaptureResponse/$defs/T4"},"coverage":{"$ref":"#/$defs/CaptureResponse/$defs/T5"},"request":{"$ref":"#/$defs/CaptureResponse/$defs/T6"},"disposition":{"$ref":"#/$defs/CaptureResponse/$defs/T7"},"terminal":{"$ref":"#/$defs/CaptureResponse/$defs/T9"},"caller_held":{"$ref":"#/$defs/CaptureResponse/$defs/T11"},"pending_member":{"$ref":"#/$defs/CaptureResponse/$defs/T12"},"preparation":{"$ref":"#/$defs/CaptureResponse/$defs/T13"},"failure":{"$ref":"#/$defs/CaptureResponse/$defs/T17"},"native":{"$ref":"#/$defs/CaptureResponse/$defs/T21"},"head_revision":{"$ref":"#/$defs/CaptureResponse/$defs/T26"},"policy_revision":{"$ref":"#/$defs/CaptureResponse/$defs/T2"}},"required":["declaration","capture_id","pid","protocol","phase","coverage","request","disposition","terminal","caller_held","pending_member","preparation","failure","native","head_revision","policy_revision"]};
const schema975 = {"type":"string","maxLength":262144};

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
if(errors === 0){
if(typeof data === "string"){
if(func3(data) > 262144){
validate3567.errors = [{}];
return false;
}
}
else {
validate3567.errors = [{}];
return false;
}
}
validate3567.errors = vErrors;
return errors === 0;
}
validate3567.evaluated = {"dynamicProps":false,"dynamicItems":false};


function validate3571(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3571.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(!(((typeof data == "number") && (!(data % 1) && !isNaN(data))) && (isFinite(data)))){
validate3571.errors = [{}];
return false;
}
if(errors === 0){
if((typeof data == "number") && (isFinite(data))){
if(data > 4294967295 || isNaN(data)){
validate3571.errors = [{}];
return false;
}
else {
if(data < 0 || isNaN(data)){
validate3571.errors = [{}];
return false;
}
}
}
}
validate3571.errors = vErrors;
return errors === 0;
}
validate3571.evaluated = {"dynamicProps":false,"dynamicItems":false};

const schema977 = {"type":"string","enum":["preparing","ready","capturing","sealed","complete","unknown","refused","retired"]};

function validate3573(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3573.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(typeof data !== "string"){
validate3573.errors = [{}];
return false;
}
if(!((((((((data === "preparing") || (data === "ready")) || (data === "capturing")) || (data === "sealed")) || (data === "complete")) || (data === "unknown")) || (data === "refused")) || (data === "retired"))){
validate3573.errors = [{}];
return false;
}
validate3573.errors = vErrors;
return errors === 0;
}
validate3573.evaluated = {"dynamicProps":false,"dynamicItems":false};

const schema978 = {"type":"object","additionalProperties":false,"properties":{"members":{"$ref":"#/$defs/CaptureResponse/$defs/T3"},"bytes":{"$ref":"#/$defs/CaptureResponse/$defs/T2"},"chain":{"$ref":"#/$defs/CaptureResponse/$defs/T2"}},"required":["members","bytes","chain"]};

function validate3575(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3575.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(errors === 0){
if(data && typeof data == "object" && !Array.isArray(data)){
let missing0;
if((((data.members === undefined) && (missing0 = "members")) || ((data.bytes === undefined) && (missing0 = "bytes"))) || ((data.chain === undefined) && (missing0 = "chain"))){
validate3575.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(((key0 === "members") || (key0 === "bytes")) || (key0 === "chain"))){
validate3575.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.members !== undefined){
const _errs2 = errors;
if(!(validate3571(data.members, {instancePath:instancePath+"/members",parentData:data,parentDataProperty:"members",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3571.errors : vErrors.concat(validate3571.errors);
errors = vErrors.length;
}
var valid0 = _errs2 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.bytes !== undefined){
const _errs3 = errors;
if(!(validate3567(data.bytes, {instancePath:instancePath+"/bytes",parentData:data,parentDataProperty:"bytes",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3567.errors : vErrors.concat(validate3567.errors);
errors = vErrors.length;
}
var valid0 = _errs3 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.chain !== undefined){
const _errs4 = errors;
if(!(validate3567(data.chain, {instancePath:instancePath+"/chain",parentData:data,parentDataProperty:"chain",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3567.errors : vErrors.concat(validate3567.errors);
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
validate3575.errors = [{}];
return false;
}
}
validate3575.errors = vErrors;
return errors === 0;
}
validate3575.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};

const schema979 = {"anyOf":[{"$ref":"#/$defs/CaptureResponse/$defs/T5"},{"type":"null"}]};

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
const _errs0 = errors;
let valid0 = false;
const _errs1 = errors;
if(!(validate3575(data, {instancePath,parentData,parentDataProperty,rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3575.errors : vErrors.concat(validate3575.errors);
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
validate3580.errors = vErrors;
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
validate3580.errors = vErrors;
evaluated0.props = props0;
return errors === 0;
}
validate3580.evaluated = {"dynamicProps":true,"dynamicItems":false};

const schema980 = {"anyOf":[{"$ref":"#/$defs/CaptureResponse/$defs/T8"},{"type":"null"}]};
const schema981 = {"type":"string","enum":["observed","closed_unknown","cancelled","abandoned","not_dispatched"]};

function validate3584(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3584.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(typeof data !== "string"){
validate3584.errors = [{}];
return false;
}
if(!(((((data === "observed") || (data === "closed_unknown")) || (data === "cancelled")) || (data === "abandoned")) || (data === "not_dispatched"))){
validate3584.errors = [{}];
return false;
}
validate3584.errors = vErrors;
return errors === 0;
}
validate3584.evaluated = {"dynamicProps":false,"dynamicItems":false};


function validate3583(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3583.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
const _errs0 = errors;
let valid0 = false;
const _errs1 = errors;
if(!(validate3584(data, {instancePath,parentData,parentDataProperty,rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3584.errors : vErrors.concat(validate3584.errors);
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
validate3583.errors = vErrors;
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
validate3583.errors = vErrors;
return errors === 0;
}
validate3583.evaluated = {"dynamicProps":false,"dynamicItems":false};

const schema982 = {"anyOf":[{"$ref":"#/$defs/CaptureResponse/$defs/T10"},{"type":"null"}]};
const schema983 = {"type":"object","additionalProperties":false,"properties":{"ordinal":{"$ref":"#/$defs/CaptureResponse/$defs/T3"},"kind":{"$ref":"#/$defs/CaptureResponse/$defs/T3"},"code":{"$ref":"#/$defs/CaptureResponse/$defs/T3"}},"required":["ordinal","kind","code"]};

function validate3588(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3588.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(errors === 0){
if(data && typeof data == "object" && !Array.isArray(data)){
let missing0;
if((((data.ordinal === undefined) && (missing0 = "ordinal")) || ((data.kind === undefined) && (missing0 = "kind"))) || ((data.code === undefined) && (missing0 = "code"))){
validate3588.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(((key0 === "ordinal") || (key0 === "kind")) || (key0 === "code"))){
validate3588.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.ordinal !== undefined){
const _errs2 = errors;
if(!(validate3571(data.ordinal, {instancePath:instancePath+"/ordinal",parentData:data,parentDataProperty:"ordinal",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3571.errors : vErrors.concat(validate3571.errors);
errors = vErrors.length;
}
var valid0 = _errs2 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.kind !== undefined){
const _errs3 = errors;
if(!(validate3571(data.kind, {instancePath:instancePath+"/kind",parentData:data,parentDataProperty:"kind",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3571.errors : vErrors.concat(validate3571.errors);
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
if(!(validate3571(data.code, {instancePath:instancePath+"/code",parentData:data,parentDataProperty:"code",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3571.errors : vErrors.concat(validate3571.errors);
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
validate3588.errors = [{}];
return false;
}
}
validate3588.errors = vErrors;
return errors === 0;
}
validate3588.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};


function validate3587(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3587.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
const _errs0 = errors;
let valid0 = false;
const _errs1 = errors;
if(!(validate3588(data, {instancePath,parentData,parentDataProperty,rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3588.errors : vErrors.concat(validate3588.errors);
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
validate3587.errors = vErrors;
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
validate3587.errors = vErrors;
evaluated0.props = props0;
return errors === 0;
}
validate3587.evaluated = {"dynamicProps":true,"dynamicItems":false};

const schema984 = {"type":"boolean"};

function validate3594(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3594.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(typeof data !== "boolean"){
validate3594.errors = [{}];
return false;
}
validate3594.errors = vErrors;
return errors === 0;
}
validate3594.evaluated = {"dynamicProps":false,"dynamicItems":false};

const schema985 = {"anyOf":[{"$ref":"#/$defs/CaptureResponse/$defs/T3"},{"type":"null"}]};

function validate3596(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3596.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
const _errs0 = errors;
let valid0 = false;
const _errs1 = errors;
if(!(validate3571(data, {instancePath,parentData,parentDataProperty,rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3571.errors : vErrors.concat(validate3571.errors);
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
validate3596.errors = vErrors;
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
validate3596.errors = vErrors;
return errors === 0;
}
validate3596.evaluated = {"dynamicProps":false,"dynamicItems":false};

const schema986 = {"anyOf":[{"$ref":"#/$defs/CaptureResponse/$defs/T14"},{"type":"null"}]};
const schema987 = {"type":"object","additionalProperties":false,"properties":{"proposal":{"$ref":"#/$defs/CaptureResponse/$defs/T2"},"reason":{"$ref":"#/$defs/CaptureResponse/$defs/T15"},"check":{"$ref":"#/$defs/CaptureResponse/$defs/T16"},"field":{"$ref":"#/$defs/CaptureResponse/$defs/T2"},"field_truncated":{"$ref":"#/$defs/CaptureResponse/$defs/T11"},"cause":{"$ref":"#/$defs/CaptureResponse/$defs/T2"},"cause_truncated":{"$ref":"#/$defs/CaptureResponse/$defs/T11"}},"required":["proposal","reason","check","field","field_truncated","cause","cause_truncated"]};
const schema988 = {"type":"string","enum":["denied","invalid_request","busy"]};

function validate3602(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3602.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(typeof data !== "string"){
validate3602.errors = [{}];
return false;
}
if(!(((data === "denied") || (data === "invalid_request")) || (data === "busy"))){
validate3602.errors = [{}];
return false;
}
validate3602.errors = vErrors;
return errors === 0;
}
validate3602.evaluated = {"dynamicProps":false,"dynamicItems":false};

const schema989 = {"type":"string","enum":["unrecorded","decode","equal","maximum","different","available","state","policy","occupied","mode","before"]};

function validate3604(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3604.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(typeof data !== "string"){
validate3604.errors = [{}];
return false;
}
if(!(((((((((((data === "unrecorded") || (data === "decode")) || (data === "equal")) || (data === "maximum")) || (data === "different")) || (data === "available")) || (data === "state")) || (data === "policy")) || (data === "occupied")) || (data === "mode")) || (data === "before"))){
validate3604.errors = [{}];
return false;
}
validate3604.errors = vErrors;
return errors === 0;
}
validate3604.evaluated = {"dynamicProps":false,"dynamicItems":false};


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
if(errors === 0){
if(data && typeof data == "object" && !Array.isArray(data)){
let missing0;
if((((((((data.proposal === undefined) && (missing0 = "proposal")) || ((data.reason === undefined) && (missing0 = "reason"))) || ((data.check === undefined) && (missing0 = "check"))) || ((data.field === undefined) && (missing0 = "field"))) || ((data.field_truncated === undefined) && (missing0 = "field_truncated"))) || ((data.cause === undefined) && (missing0 = "cause"))) || ((data.cause_truncated === undefined) && (missing0 = "cause_truncated"))){
validate3600.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(((((((key0 === "proposal") || (key0 === "reason")) || (key0 === "check")) || (key0 === "field")) || (key0 === "field_truncated")) || (key0 === "cause")) || (key0 === "cause_truncated"))){
validate3600.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.proposal !== undefined){
const _errs2 = errors;
if(!(validate3567(data.proposal, {instancePath:instancePath+"/proposal",parentData:data,parentDataProperty:"proposal",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3567.errors : vErrors.concat(validate3567.errors);
errors = vErrors.length;
}
var valid0 = _errs2 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.reason !== undefined){
const _errs3 = errors;
if(!(validate3602(data.reason, {instancePath:instancePath+"/reason",parentData:data,parentDataProperty:"reason",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3602.errors : vErrors.concat(validate3602.errors);
errors = vErrors.length;
}
var valid0 = _errs3 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.check !== undefined){
const _errs4 = errors;
if(!(validate3604(data.check, {instancePath:instancePath+"/check",parentData:data,parentDataProperty:"check",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3604.errors : vErrors.concat(validate3604.errors);
errors = vErrors.length;
}
var valid0 = _errs4 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.field !== undefined){
const _errs5 = errors;
if(!(validate3567(data.field, {instancePath:instancePath+"/field",parentData:data,parentDataProperty:"field",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3567.errors : vErrors.concat(validate3567.errors);
errors = vErrors.length;
}
var valid0 = _errs5 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.field_truncated !== undefined){
const _errs6 = errors;
if(!(validate3594(data.field_truncated, {instancePath:instancePath+"/field_truncated",parentData:data,parentDataProperty:"field_truncated",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3594.errors : vErrors.concat(validate3594.errors);
errors = vErrors.length;
}
var valid0 = _errs6 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.cause !== undefined){
const _errs7 = errors;
if(!(validate3567(data.cause, {instancePath:instancePath+"/cause",parentData:data,parentDataProperty:"cause",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3567.errors : vErrors.concat(validate3567.errors);
errors = vErrors.length;
}
var valid0 = _errs7 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.cause_truncated !== undefined){
const _errs8 = errors;
if(!(validate3594(data.cause_truncated, {instancePath:instancePath+"/cause_truncated",parentData:data,parentDataProperty:"cause_truncated",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3594.errors : vErrors.concat(validate3594.errors);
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
validate3600.errors = [{}];
return false;
}
}
validate3600.errors = vErrors;
return errors === 0;
}
validate3600.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};


function validate3599(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3599.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
const _errs0 = errors;
let valid0 = false;
const _errs1 = errors;
if(!(validate3600(data, {instancePath,parentData,parentDataProperty,rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3600.errors : vErrors.concat(validate3600.errors);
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
validate3599.errors = vErrors;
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
validate3599.errors = vErrors;
evaluated0.props = props0;
return errors === 0;
}
validate3599.evaluated = {"dynamicProps":true,"dynamicItems":false};

const schema990 = {"anyOf":[{"$ref":"#/$defs/CaptureResponse/$defs/T18"},{"type":"null"}]};
const schema991 = {"type":"object","additionalProperties":false,"properties":{"reason":{"$ref":"#/$defs/CaptureResponse/$defs/T19"},"operation":{"$ref":"#/$defs/CaptureResponse/$defs/T20"},"prefix":{"$ref":"#/$defs/CaptureResponse/$defs/T5"}},"required":["reason","operation","prefix"]};
const schema109 = {"type":"string","enum":["caller_closed","controller_release","recovered_incomplete","transport_failure","capture_failure","preparation_failure"]};

function validate3614(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3614.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(typeof data !== "string"){
validate3614.errors = [{}];
return false;
}
if(!((((((data === "caller_closed") || (data === "controller_release")) || (data === "recovered_incomplete")) || (data === "transport_failure")) || (data === "capture_failure")) || (data === "preparation_failure"))){
validate3614.errors = [{}];
return false;
}
validate3614.errors = vErrors;
return errors === 0;
}
validate3614.evaluated = {"dynamicProps":false,"dynamicItems":false};

const schema110 = {"type":"string","enum":["none","callback","begin","append","seal"]};

function validate3616(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3616.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(typeof data !== "string"){
validate3616.errors = [{}];
return false;
}
if(!(((((data === "none") || (data === "callback")) || (data === "begin")) || (data === "append")) || (data === "seal"))){
validate3616.errors = [{}];
return false;
}
validate3616.errors = vErrors;
return errors === 0;
}
validate3616.evaluated = {"dynamicProps":false,"dynamicItems":false};


function validate3613(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3613.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(errors === 0){
if(data && typeof data == "object" && !Array.isArray(data)){
let missing0;
if((((data.reason === undefined) && (missing0 = "reason")) || ((data.operation === undefined) && (missing0 = "operation"))) || ((data.prefix === undefined) && (missing0 = "prefix"))){
validate3613.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(((key0 === "reason") || (key0 === "operation")) || (key0 === "prefix"))){
validate3613.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.reason !== undefined){
const _errs2 = errors;
if(!(validate3614(data.reason, {instancePath:instancePath+"/reason",parentData:data,parentDataProperty:"reason",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3614.errors : vErrors.concat(validate3614.errors);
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
if(!(validate3616(data.operation, {instancePath:instancePath+"/operation",parentData:data,parentDataProperty:"operation",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3616.errors : vErrors.concat(validate3616.errors);
errors = vErrors.length;
}
var valid0 = _errs3 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.prefix !== undefined){
const _errs4 = errors;
if(!(validate3575(data.prefix, {instancePath:instancePath+"/prefix",parentData:data,parentDataProperty:"prefix",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3575.errors : vErrors.concat(validate3575.errors);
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
validate3613.errors = [{}];
return false;
}
}
validate3613.errors = vErrors;
return errors === 0;
}
validate3613.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};


function validate3612(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3612.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
const _errs0 = errors;
let valid0 = false;
const _errs1 = errors;
if(!(validate3613(data, {instancePath,parentData,parentDataProperty,rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3613.errors : vErrors.concat(validate3613.errors);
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
validate3612.errors = vErrors;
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
validate3612.errors = vErrors;
evaluated0.props = props0;
return errors === 0;
}
validate3612.evaluated = {"dynamicProps":true,"dynamicItems":false};

const schema994 = {"anyOf":[{"$ref":"#/$defs/CaptureResponse/$defs/T22"},{"type":"null"}]};
const schema995 = {"type":"object","additionalProperties":false,"properties":{"id":{"$ref":"#/$defs/CaptureResponse/$defs/T2"},"source":{"$ref":"#/$defs/CaptureResponse/$defs/T2"},"phase":{"$ref":"#/$defs/CaptureResponse/$defs/T23"},"attempt":{"$ref":"#/$defs/CaptureResponse/$defs/T24"},"executor":{"$ref":"#/$defs/CaptureResponse/$defs/T24"},"reconcile_before_ms":{"$ref":"#/$defs/CaptureResponse/$defs/T24"},"observations":{"$ref":"#/$defs/CaptureResponse/$defs/T25"},"position":{"$ref":"#/$defs/CaptureResponse/$defs/T2"}},"required":["id","source","phase","attempt","executor","reconcile_before_ms","observations","position"]};
const schema89 = {"type":"string","enum":["pending","authorized","unknown","observed","cancelled","closed_unknown"]};

function validate3625(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3625.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(typeof data !== "string"){
validate3625.errors = [{}];
return false;
}
if(!((((((data === "pending") || (data === "authorized")) || (data === "unknown")) || (data === "observed")) || (data === "cancelled")) || (data === "closed_unknown"))){
validate3625.errors = [{}];
return false;
}
validate3625.errors = vErrors;
return errors === 0;
}
validate3625.evaluated = {"dynamicProps":false,"dynamicItems":false};

const schema997 = {"anyOf":[{"$ref":"#/$defs/CaptureResponse/$defs/T2"},{"type":"null"}]};

function validate3627(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3627.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
const _errs0 = errors;
let valid0 = false;
const _errs1 = errors;
if(!(validate3567(data, {instancePath,parentData,parentDataProperty,rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3567.errors : vErrors.concat(validate3567.errors);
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
validate3627.errors = vErrors;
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
validate3627.errors = vErrors;
return errors === 0;
}
validate3627.evaluated = {"dynamicProps":false,"dynamicItems":false};

const schema67 = {"type":"integer","minimum":0,"maximum":65535};

function validate3632(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3632.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(!(((typeof data == "number") && (!(data % 1) && !isNaN(data))) && (isFinite(data)))){
validate3632.errors = [{}];
return false;
}
if(errors === 0){
if((typeof data == "number") && (isFinite(data))){
if(data > 65535 || isNaN(data)){
validate3632.errors = [{}];
return false;
}
else {
if(data < 0 || isNaN(data)){
validate3632.errors = [{}];
return false;
}
}
}
}
validate3632.errors = vErrors;
return errors === 0;
}
validate3632.evaluated = {"dynamicProps":false,"dynamicItems":false};


function validate3622(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3622.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(errors === 0){
if(data && typeof data == "object" && !Array.isArray(data)){
let missing0;
if(((((((((data.id === undefined) && (missing0 = "id")) || ((data.source === undefined) && (missing0 = "source"))) || ((data.phase === undefined) && (missing0 = "phase"))) || ((data.attempt === undefined) && (missing0 = "attempt"))) || ((data.executor === undefined) && (missing0 = "executor"))) || ((data.reconcile_before_ms === undefined) && (missing0 = "reconcile_before_ms"))) || ((data.observations === undefined) && (missing0 = "observations"))) || ((data.position === undefined) && (missing0 = "position"))){
validate3622.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!((((((((key0 === "id") || (key0 === "source")) || (key0 === "phase")) || (key0 === "attempt")) || (key0 === "executor")) || (key0 === "reconcile_before_ms")) || (key0 === "observations")) || (key0 === "position"))){
validate3622.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.id !== undefined){
const _errs2 = errors;
if(!(validate3567(data.id, {instancePath:instancePath+"/id",parentData:data,parentDataProperty:"id",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3567.errors : vErrors.concat(validate3567.errors);
errors = vErrors.length;
}
var valid0 = _errs2 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.source !== undefined){
const _errs3 = errors;
if(!(validate3567(data.source, {instancePath:instancePath+"/source",parentData:data,parentDataProperty:"source",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3567.errors : vErrors.concat(validate3567.errors);
errors = vErrors.length;
}
var valid0 = _errs3 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.phase !== undefined){
const _errs4 = errors;
if(!(validate3625(data.phase, {instancePath:instancePath+"/phase",parentData:data,parentDataProperty:"phase",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3625.errors : vErrors.concat(validate3625.errors);
errors = vErrors.length;
}
var valid0 = _errs4 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.attempt !== undefined){
const _errs5 = errors;
if(!(validate3627(data.attempt, {instancePath:instancePath+"/attempt",parentData:data,parentDataProperty:"attempt",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3627.errors : vErrors.concat(validate3627.errors);
errors = vErrors.length;
}
var valid0 = _errs5 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.executor !== undefined){
const _errs6 = errors;
if(!(validate3627(data.executor, {instancePath:instancePath+"/executor",parentData:data,parentDataProperty:"executor",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3627.errors : vErrors.concat(validate3627.errors);
errors = vErrors.length;
}
var valid0 = _errs6 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.reconcile_before_ms !== undefined){
const _errs7 = errors;
if(!(validate3627(data.reconcile_before_ms, {instancePath:instancePath+"/reconcile_before_ms",parentData:data,parentDataProperty:"reconcile_before_ms",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3627.errors : vErrors.concat(validate3627.errors);
errors = vErrors.length;
}
var valid0 = _errs7 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.observations !== undefined){
const _errs8 = errors;
if(!(validate3632(data.observations, {instancePath:instancePath+"/observations",parentData:data,parentDataProperty:"observations",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3632.errors : vErrors.concat(validate3632.errors);
errors = vErrors.length;
}
var valid0 = _errs8 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.position !== undefined){
const _errs9 = errors;
if(!(validate3567(data.position, {instancePath:instancePath+"/position",parentData:data,parentDataProperty:"position",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3567.errors : vErrors.concat(validate3567.errors);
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
validate3622.errors = [{}];
return false;
}
}
validate3622.errors = vErrors;
return errors === 0;
}
validate3622.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};


function validate3621(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3621.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
const _errs0 = errors;
let valid0 = false;
const _errs1 = errors;
if(!(validate3622(data, {instancePath,parentData,parentDataProperty,rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3622.errors : vErrors.concat(validate3622.errors);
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
validate3621.errors = vErrors;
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
validate3621.errors = vErrors;
evaluated0.props = props0;
return errors === 0;
}
validate3621.evaluated = {"dynamicProps":true,"dynamicItems":false};

const schema999 = {"type":"object","additionalProperties":false,"properties":{"origin":{"$ref":"#/$defs/CaptureResponse/$defs/T2"},"operation":{"$ref":"#/$defs/CaptureResponse/$defs/T2"},"ordinal":{"$ref":"#/$defs/CaptureResponse/$defs/T3"}},"required":["origin","operation","ordinal"]};

function validate3637(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3637.evaluated;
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
validate3637.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(((key0 === "origin") || (key0 === "operation")) || (key0 === "ordinal"))){
validate3637.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.origin !== undefined){
const _errs2 = errors;
if(!(validate3567(data.origin, {instancePath:instancePath+"/origin",parentData:data,parentDataProperty:"origin",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3567.errors : vErrors.concat(validate3567.errors);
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
if(!(validate3567(data.operation, {instancePath:instancePath+"/operation",parentData:data,parentDataProperty:"operation",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3567.errors : vErrors.concat(validate3567.errors);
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
if(!(validate3571(data.ordinal, {instancePath:instancePath+"/ordinal",parentData:data,parentDataProperty:"ordinal",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3571.errors : vErrors.concat(validate3571.errors);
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
validate3637.errors = [{}];
return false;
}
}
validate3637.errors = vErrors;
return errors === 0;
}
validate3637.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};


function validate3566(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3566.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(errors === 0){
if(data && typeof data == "object" && !Array.isArray(data)){
let missing0;
if(((((((((((((((((data.declaration === undefined) && (missing0 = "declaration")) || ((data.capture_id === undefined) && (missing0 = "capture_id"))) || ((data.pid === undefined) && (missing0 = "pid"))) || ((data.protocol === undefined) && (missing0 = "protocol"))) || ((data.phase === undefined) && (missing0 = "phase"))) || ((data.coverage === undefined) && (missing0 = "coverage"))) || ((data.request === undefined) && (missing0 = "request"))) || ((data.disposition === undefined) && (missing0 = "disposition"))) || ((data.terminal === undefined) && (missing0 = "terminal"))) || ((data.caller_held === undefined) && (missing0 = "caller_held"))) || ((data.pending_member === undefined) && (missing0 = "pending_member"))) || ((data.preparation === undefined) && (missing0 = "preparation"))) || ((data.failure === undefined) && (missing0 = "failure"))) || ((data.native === undefined) && (missing0 = "native"))) || ((data.head_revision === undefined) && (missing0 = "head_revision"))) || ((data.policy_revision === undefined) && (missing0 = "policy_revision"))){
validate3566.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!(func1.call(schema974.properties, key0))){
validate3566.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.declaration !== undefined){
const _errs2 = errors;
if(!(validate3567(data.declaration, {instancePath:instancePath+"/declaration",parentData:data,parentDataProperty:"declaration",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3567.errors : vErrors.concat(validate3567.errors);
errors = vErrors.length;
}
var valid0 = _errs2 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.capture_id !== undefined){
const _errs3 = errors;
if(!(validate3567(data.capture_id, {instancePath:instancePath+"/capture_id",parentData:data,parentDataProperty:"capture_id",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3567.errors : vErrors.concat(validate3567.errors);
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
if(!(validate3567(data.pid, {instancePath:instancePath+"/pid",parentData:data,parentDataProperty:"pid",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3567.errors : vErrors.concat(validate3567.errors);
errors = vErrors.length;
}
var valid0 = _errs4 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.protocol !== undefined){
const _errs5 = errors;
if(!(validate3571(data.protocol, {instancePath:instancePath+"/protocol",parentData:data,parentDataProperty:"protocol",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3571.errors : vErrors.concat(validate3571.errors);
errors = vErrors.length;
}
var valid0 = _errs5 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.phase !== undefined){
const _errs6 = errors;
if(!(validate3573(data.phase, {instancePath:instancePath+"/phase",parentData:data,parentDataProperty:"phase",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3573.errors : vErrors.concat(validate3573.errors);
errors = vErrors.length;
}
var valid0 = _errs6 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.coverage !== undefined){
const _errs7 = errors;
if(!(validate3575(data.coverage, {instancePath:instancePath+"/coverage",parentData:data,parentDataProperty:"coverage",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3575.errors : vErrors.concat(validate3575.errors);
errors = vErrors.length;
}
var valid0 = _errs7 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.request !== undefined){
const _errs8 = errors;
if(!(validate3580(data.request, {instancePath:instancePath+"/request",parentData:data,parentDataProperty:"request",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3580.errors : vErrors.concat(validate3580.errors);
errors = vErrors.length;
}
var valid0 = _errs8 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.disposition !== undefined){
const _errs9 = errors;
if(!(validate3583(data.disposition, {instancePath:instancePath+"/disposition",parentData:data,parentDataProperty:"disposition",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3583.errors : vErrors.concat(validate3583.errors);
errors = vErrors.length;
}
var valid0 = _errs9 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.terminal !== undefined){
const _errs10 = errors;
if(!(validate3587(data.terminal, {instancePath:instancePath+"/terminal",parentData:data,parentDataProperty:"terminal",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3587.errors : vErrors.concat(validate3587.errors);
errors = vErrors.length;
}
var valid0 = _errs10 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.caller_held !== undefined){
const _errs11 = errors;
if(!(validate3594(data.caller_held, {instancePath:instancePath+"/caller_held",parentData:data,parentDataProperty:"caller_held",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3594.errors : vErrors.concat(validate3594.errors);
errors = vErrors.length;
}
var valid0 = _errs11 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.pending_member !== undefined){
const _errs12 = errors;
if(!(validate3596(data.pending_member, {instancePath:instancePath+"/pending_member",parentData:data,parentDataProperty:"pending_member",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3596.errors : vErrors.concat(validate3596.errors);
errors = vErrors.length;
}
var valid0 = _errs12 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.preparation !== undefined){
const _errs13 = errors;
if(!(validate3599(data.preparation, {instancePath:instancePath+"/preparation",parentData:data,parentDataProperty:"preparation",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3599.errors : vErrors.concat(validate3599.errors);
errors = vErrors.length;
}
var valid0 = _errs13 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.failure !== undefined){
const _errs14 = errors;
if(!(validate3612(data.failure, {instancePath:instancePath+"/failure",parentData:data,parentDataProperty:"failure",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3612.errors : vErrors.concat(validate3612.errors);
errors = vErrors.length;
}
var valid0 = _errs14 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.native !== undefined){
const _errs15 = errors;
if(!(validate3621(data.native, {instancePath:instancePath+"/native",parentData:data,parentDataProperty:"native",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3621.errors : vErrors.concat(validate3621.errors);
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
if(!(validate3637(data.head_revision, {instancePath:instancePath+"/head_revision",parentData:data,parentDataProperty:"head_revision",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3637.errors : vErrors.concat(validate3637.errors);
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
if(!(validate3567(data.policy_revision, {instancePath:instancePath+"/policy_revision",parentData:data,parentDataProperty:"policy_revision",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3567.errors : vErrors.concat(validate3567.errors);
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
validate3566.errors = [{}];
return false;
}
}
validate3566.errors = vErrors;
return errors === 0;
}
validate3566.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};


function validate3565(data, {instancePath="", parentData, parentDataProperty, rootData=data, dynamicAnchors={}}={}){
let vErrors = null;
let errors = 0;
const evaluated0 = validate3565.evaluated;
if(evaluated0.dynamicProps){
evaluated0.props = undefined;
}
if(evaluated0.dynamicItems){
evaluated0.items = undefined;
}
if(errors === 0){
if(data && typeof data == "object" && !Array.isArray(data)){
let missing0;
if(((data.observation === undefined) && (missing0 = "observation")) || ((data.protocol_status === undefined) && (missing0 = "protocol_status"))){
validate3565.errors = [{}];
return false;
}
else {
const _errs1 = errors;
for(const key0 in data){
if(!((key0 === "observation") || (key0 === "protocol_status"))){
validate3565.errors = [{}];
return false;
break;
}
}
if(_errs1 === errors){
if(data.observation !== undefined){
const _errs2 = errors;
if(!(validate3566(data.observation, {instancePath:instancePath+"/observation",parentData:data,parentDataProperty:"observation",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3566.errors : vErrors.concat(validate3566.errors);
errors = vErrors.length;
}
var valid0 = _errs2 === errors;
}
else {
var valid0 = true;
}
if(valid0){
if(data.protocol_status !== undefined){
const _errs3 = errors;
if(!(validate3596(data.protocol_status, {instancePath:instancePath+"/protocol_status",parentData:data,parentDataProperty:"protocol_status",rootData,dynamicAnchors}))){
vErrors = vErrors === null ? validate3596.errors : vErrors.concat(validate3596.errors);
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
validate3565.errors = [{}];
return false;
}
}
validate3565.errors = vErrors;
return errors === 0;
}
validate3565.evaluated = {"props":true,"dynamicProps":false,"dynamicItems":false};
