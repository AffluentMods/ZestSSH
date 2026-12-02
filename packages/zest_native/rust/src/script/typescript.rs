//! TypeScript for scripts (5.0): its types taken out, nothing compiled. oxc's parser reads the
//! script as TypeScript, and every part of it that is only a type (annotations, interfaces, type
//! aliases, `as` and `satisfies`, the non-null `!`, generics, `declare`, access modifiers,
//! `implements`, type-only imports and exports, a function's `this` parameter, overloads) is
//! turned into blanks of the same length, line ends kept. What is left is the script's JavaScript,
//! every byte of it where it was, so QuickJS's errors name the line and column the person wrote
//! (QuickJS counts columns in bytes). The approach of ts-blank-space, and of Node.js's
//! --experimental-strip-types.
//!
//! What TypeScript would have to write code for is refused, saying where: `enum`, a `namespace`
//! that holds code, a constructor's parameter properties, `import x = require(...)`, `export =`
//! and decorators. So is JSX (a script is .ts, never .tsx).
//!
//! Two checks after the blanking: the result is read again as JavaScript, and the statements and
//! class members must start where TypeScript's did. A type that ended a line could otherwise leave
//! the next line to run on from it (`x as T` then a line starting with `(`), and the script would
//! mean something else; that is refused, asking for a semicolon. A type-only statement turned into
//! blanks starts with a `;`, so the lines around it stay apart.
//!
//! Bounded: at most [MAX_SOURCE] bytes, read on a thread of its own ([STRIP_STACK]) of which the
//! parser and the walk use at most [STRIP_STACK_USED] (the parser stops past it: our fork of it,
//! vendor/oxc_parser), and parts nested at most [MAX_DEPTH] deep, so a script can never run the
//! thread out of stack.

use oxc_allocator::Allocator;
use oxc_ast::AstKind;
use oxc_ast::ast::*;
use oxc_ast_visit::{Visit, walk};
use oxc_parser::{ParseOptions, Parser};
use oxc_span::{GetSpan, SourceType, Span};

use super::MAX_SOURCE;

/// How deep a script's parts may nest, in the nodes of its syntax tree (a call in a call in a
/// call...): far past what a script needs.
pub const MAX_DEPTH: u32 = 1000;

/// The stack of the thread the types are taken out on (its own, whatever thread asks).
pub const STRIP_STACK: usize = 16 << 20;

/// The most of [STRIP_STACK] reading the script and walking it may use. The parser reads nesting
/// by recursion, as deep as a script nests: past this it stops (our fork of oxc_parser,
/// vendor/oxc_parser, ParseOptions::max_stack), so no script can run the thread out of stack.
pub const STRIP_STACK_USED: usize = 8 << 20;

/// Why a script could not be made JavaScript, and where (from 1; the column in bytes, as QuickJS
/// counts it).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StripError {
    pub message: String,
    pub line: Option<u32>,
    pub column: Option<u32>,
}

impl StripError {
    fn at(source: &str, offset: u32, message: impl Into<String>) -> Self {
        let (line, column) = line_column(source, offset);
        StripError { message: message.into(), line: Some(line), column: Some(column) }
    }
}

/// The line and column (from 1, the column in bytes) of byte [offset] of [source].
pub fn line_column(source: &str, offset: u32) -> (u32, u32) {
    let bytes = source.as_bytes();
    let end = (offset as usize).min(bytes.len());
    let before = &bytes[..end];
    let line = before.iter().filter(|&&b| b == b'\n').count() as u32 + 1;
    let line_start = before.iter().rposition(|&b| b == b'\n').map_or(0, |i| i + 1);
    (line, (end - line_start) as u32 + 1)
}

const ENUM: &str = "TypeScript's enum is not supported: ZestSSH takes a script's types out and runs the rest \
                    as it is, and an enum is code TypeScript would write. Use an object instead, such as \
                    const Color = { Red: 'red', Green: 'green' } as const.";
const NAMESPACE: &str = "A TypeScript namespace that holds code is not supported: ZestSSH only takes types out. \
                         Use an object or functions instead (a namespace of types alone is fine).";
const PARAMETER_PROPERTY: &str = "A constructor parameter marked public, private, protected, readonly or override is \
                                  not supported: it is code TypeScript would write, and ZestSSH only takes types \
                                  out. Declare the field in the class and set it in the constructor.";
const IMPORT_REQUIRE: &str = "import ... = require(...) is not supported: a script loads no modules.";
const EXPORT_EQUALS: &str = "export = is not supported: a script exports nothing.";
const DECORATOR: &str = "Decorators are not supported in scripts.";
const RUNS_ON: &str = "Once its types are taken out, this line would run on from the one before it: end the line \
                       before with a semicolon (;).";

fn too_deep() -> String {
    "The script nests too deeply to read as TypeScript: take some of its nesting apart (into functions or variables).".to_string()
}

/// [source] (TypeScript) as JavaScript: its types turned into blanks, every other byte where it
/// was. Or why not, and where. On a thread of its own, of [STRIP_STACK].
pub fn strip_types(source: &str) -> Result<String, StripError> {
    if source.len() > MAX_SOURCE {
        return Err(StripError {
            message: format!("The script is {} bytes; a script may be {MAX_SOURCE} bytes at most.", source.len()),
            line: None,
            column: None,
        });
    }
    let owned = source.to_string();
    let failed = |what: &str| StripError {
        message: format!("The script's types could not be taken out ({what})."),
        line: None,
        column: None,
    };
    std::thread::Builder::new()
        .name("zest-script-types".into())
        .stack_size(STRIP_STACK)
        .spawn(move || strip_here(&owned))
        .map_err(|_| failed("no thread"))?
        .join()
        .unwrap_or_else(|_| Err(failed("it failed")))
}

/// An address in the caller's frame: where its stack is now (it grows down on every target the
/// app is built for).
#[inline(never)]
fn stack_address() -> usize {
    let marker = 0u8;
    std::hint::black_box(&marker) as *const u8 as usize
}

/// [strip_types], on this thread, which has [STRIP_STACK].
fn strip_here(source: &str) -> Result<String, StripError> {
    let floor = stack_address().saturating_sub(STRIP_STACK_USED);
    let options = ParseOptions { preserve_parens: true, max_stack: Some(STRIP_STACK_USED), ..ParseOptions::default() };
    let allocator = Allocator::default();
    // A module: strict, and await at its top, as a script runs (QuickJS's global evaluation with
    // top-level await). An import or export of a value is left for QuickJS to refuse.
    let parsed = Parser::new(&allocator, source, SourceType::ts().with_module(true)).with_options(options).parse();
    if let Some(error) = first_error(source, &parsed.diagnostics, parsed.fatal_error) {
        return Err(error);
    }

    let mut stripper = Stripper::new(source, floor);
    stripper.visit_program(&parsed.program);
    if let Some(error) = stripper.refused.take() {
        return Err(error);
    }
    let output = stripper.output();

    // The JavaScript left must read as JavaScript, its statements and class members starting
    // where TypeScript's did.
    let js_allocator = Allocator::default();
    let js = Parser::new(&js_allocator, &output, SourceType::mjs()).with_options(options).parse();
    if let Some(mut error) = first_error(&output, &js.diagnostics, js.fatal_error) {
        error.message = format!("{} (once its types are taken out)", error.message);
        return Err(error);
    }
    let mut starts = Starts { floor, ..Starts::default() };
    starts.visit_program(&js.program);
    if starts.too_deep {
        return Err(StripError { message: too_deep(), line: None, column: None });
    }
    let bytes = output.as_bytes();
    let mut expected: Vec<u32> = stripper.starts.iter().map(|&s| skip_trivia(bytes, s)).collect();
    expected.sort_unstable();
    expected.dedup();
    let mut found = starts.starts;
    found.sort_unstable();
    found.dedup();
    if expected != found {
        let at = expected
            .iter()
            .find(|s| found.binary_search(s).is_err())
            .or_else(|| found.iter().find(|s| expected.binary_search(s).is_err()))
            .copied()
            .unwrap_or(0);
        return Err(StripError::at(source, at, RUNS_ON));
    }
    Ok(output)
}

/// The first error the parser reported, where it is.
fn first_error(source: &str, diagnostics: &oxc_diagnostics::Diagnostics, fatal: bool) -> Option<StripError> {
    let Some(error) = diagnostics.errors().next() else {
        return fatal.then(|| StripError { message: "The script could not be read.".into(), line: None, column: None });
    };
    let mut message = error.message.to_string();
    // Past ParseOptions::max_stack (vendor/oxc_parser).
    if message == "The source nests too deeply to be read" {
        message = too_deep();
    }
    if let Some(help) = &error.help {
        message = format!("{message} ({help})");
    }
    let label = error.labels.iter().find(|l| l.primary()).or_else(|| error.labels.first());
    Some(match label {
        Some(label) => StripError::at(source, label.offset(), message),
        None => StripError { message, line: None, column: None },
    })
}

/// Whether [b] at [i] of [bytes] starts one of JavaScript's white spaces or line ends, and how
/// many bytes it takes.
fn space_at(bytes: &[u8], i: usize) -> usize {
    match bytes[i] {
        b' ' | b'\t' | b'\n' | b'\r' | 0x0b | 0x0c => 1,
        0xc2 if bytes.get(i + 1) == Some(&0xa0) => 2,
        0xe1 if bytes.get(i + 1..i + 3) == Some(&[0x9a, 0x80]) => 3,
        0xe2 if matches!(bytes.get(i + 1..i + 3), Some([0x80, 0x80..=0x8a | 0xa8 | 0xa9 | 0xaf]) | Some([0x81, 0x9f])) => 3,
        0xe3 if bytes.get(i + 1..i + 3) == Some(&[0x80, 0x80]) => 3,
        0xef if bytes.get(i + 1..i + 3) == Some(&[0xbb, 0xbf]) => 3,
        _ => 0,
    }
}

/// The first place at or after [at] in [bytes] that is not white space or a comment (between two
/// tokens, where nothing else can be).
fn skip_trivia(bytes: &[u8], at: u32) -> u32 {
    let mut i = at as usize;
    while i < bytes.len() {
        let n = space_at(bytes, i);
        if n > 0 {
            i += n;
            continue;
        }
        if bytes[i] == b'/' && bytes.get(i + 1) == Some(&b'/') {
            while i < bytes.len() && !matches!(bytes[i], b'\n' | b'\r') && !(bytes[i] == 0xe2 && matches!(bytes.get(i + 1..i + 3), Some([0x80, 0xa8 | 0xa9]))) {
                i += 1;
            }
            continue;
        }
        if bytes[i] == b'/' && bytes.get(i + 1) == Some(&b'*') {
            i += 2;
            while i < bytes.len() && !(bytes[i] == b'*' && bytes.get(i + 1) == Some(&b'/')) {
                i += 1;
            }
            i = (i + 2).min(bytes.len());
            continue;
        }
        break;
    }
    i as u32
}

/// Where a key ends: past its `]` where it is computed.
fn key_end(bytes: &[u8], key: &PropertyKey<'_>) -> u32 {
    let end = key.span().end;
    let next = skip_trivia(bytes, end);
    if bytes.get(next as usize) == Some(&b']') { next + 1 } else { end }
}

/// The ASCII word (letters, digits, `_` and `$`) at [at] of [bytes]; empty where there is none.
fn word_at(bytes: &[u8], at: u32) -> &[u8] {
    let start = (at as usize).min(bytes.len());
    let mut end = start;
    while end < bytes.len() && (bytes[end].is_ascii_alphanumeric() || bytes[end] == b'_' || bytes[end] == b'$') {
        end += 1;
    }
    &bytes[start..end]
}

/// The TypeScript-only modifiers a class member can have before its name.
const TS_MODIFIERS: [&str; 7] = ["public", "private", "protected", "readonly", "override", "declare", "abstract"];
/// JavaScript's own, which stay.
const JS_MODIFIERS: [&str; 5] = ["static", "async", "get", "set", "accessor"];

struct Stripper<'s> {
    source: &'s str,
    /// The byte ranges turned into blanks.
    blanks: Vec<(u32, u32)>,
    /// Bytes written after the blanking: a `;` at the start of a statement turned into blanks, an
    /// arrow function's `)` moved past its return type.
    writes: Vec<(u32, u8)>,
    /// Where each statement and class member TypeScript has starts (before the blanking).
    starts: Vec<u32>,
    refused: Option<StripError>,
    depth: u32,
    /// The lowest stack address the walk may reach.
    floor: usize,
}

impl<'s> Stripper<'s> {
    fn new(source: &'s str, floor: usize) -> Self {
        Stripper { source, blanks: vec![], writes: vec![], starts: vec![], refused: None, depth: 0, floor }
    }

    fn bytes(&self) -> &'s [u8] {
        self.source.as_bytes()
    }

    fn blank(&mut self, start: u32, end: u32) {
        if start < end {
            self.blanks.push((start, end));
        }
    }

    fn blank_span(&mut self, span: Span) {
        self.blank(span.start, span.end);
    }

    /// [span] (a whole statement or class member) blanked, a `;` at its start so the code around
    /// it stays apart.
    fn blank_whole(&mut self, span: Span) {
        self.blank_span(span);
        if span.start < span.end {
            self.writes.push((span.start, b';'));
        }
    }

    /// [span] and the comma after it, where there is one (an import or export of a type in a list).
    fn blank_with_comma(&mut self, span: Span) {
        self.blank_span(span);
        let next = skip_trivia(self.bytes(), span.end);
        if self.bytes().get(next as usize) == Some(&b',') {
            self.blank(next, next + 1);
        }
    }

    /// The one character [c] at the first token from [at], where it is there.
    fn blank_char_after(&mut self, at: u32, c: u8) {
        let next = skip_trivia(self.bytes(), at);
        if self.bytes().get(next as usize) == Some(&c) {
            self.blank(next, next + 1);
        }
    }

    /// TypeScript's modifiers among the words from [from] up to [until] (a member's name).
    fn blank_modifiers(&mut self, from: u32, until: u32) {
        let bytes = self.bytes();
        let mut at = from;
        loop {
            at = skip_trivia(bytes, at);
            let word = word_at(bytes, at);
            if at >= until || word.is_empty() || at + word.len() as u32 > until {
                return;
            }
            if TS_MODIFIERS.iter().any(|m| m.as_bytes() == word) {
                self.blank(at, at + word.len() as u32);
            } else if !JS_MODIFIERS.iter().any(|m| m.as_bytes() == word) {
                return;
            }
            at += word.len() as u32;
        }
    }

    fn refuse(&mut self, at: u32, message: impl Into<String>) {
        if self.refused.is_none() {
            self.refused = Some(StripError::at(self.source, at, message));
        }
    }

    /// Whether the walk goes no deeper here (and the script is refused): past [MAX_DEPTH].
    fn too_deep(&mut self, at: u32) -> bool {
        if self.depth <= MAX_DEPTH && self.refused.is_none() && stack_address() >= self.floor {
            return false;
        }
        self.refuse(at, too_deep());
        true
    }

    /// Whether [statement] is TypeScript alone (turned into blanks whole), or why it cannot be.
    fn type_only(&self, statement: &Statement<'_>) -> Result<bool, &'static str> {
        Ok(match statement {
            Statement::TSTypeAliasDeclaration(_)
            | Statement::TSInterfaceDeclaration(_)
            | Statement::TSGlobalDeclaration(_)
            | Statement::TSExternalModuleDeclaration(_)
            | Statement::TSNamespaceExportDeclaration(_) => true,
            Statement::TSEnumDeclaration(e) => e.declare || return Err(ENUM),
            Statement::TSNamespaceDeclaration(n) => n.declare || namespace_holds_types_only(n) || return Err(NAMESPACE),
            Statement::TSImportEqualsDeclaration(d) => d.import_kind.is_type() || return Err(IMPORT_REQUIRE),
            Statement::TSExportAssignment(_) => return Err(EXPORT_EQUALS),
            Statement::VariableDeclaration(v) => v.declare,
            Statement::FunctionDeclaration(f) => f.declare || f.body.is_none(),
            Statement::ClassDeclaration(c) => c.declare,
            Statement::ImportDeclaration(i) => i.import_kind.is_type(),
            Statement::ExportNamedDeclaration(e) => e.export_kind.is_type(),
            Statement::ExportFromDeclaration(e) => e.export_kind.is_type(),
            Statement::ExportAllDeclaration(e) => e.export_kind.is_type(),
            Statement::ExportDeclaration(e) => match &e.declaration {
                Declaration::TSTypeAliasDeclaration(_)
                | Declaration::TSInterfaceDeclaration(_)
                | Declaration::TSGlobalDeclaration(_)
                | Declaration::TSExternalModuleDeclaration(_) => true,
                Declaration::TSEnumDeclaration(e) => e.declare || return Err(ENUM),
                Declaration::TSNamespaceDeclaration(n) => {
                    n.declare || namespace_holds_types_only(n) || return Err(NAMESPACE)
                }
                Declaration::TSImportEqualsDeclaration(d) => d.import_kind.is_type() || return Err(IMPORT_REQUIRE),
                Declaration::VariableDeclaration(v) => v.declare,
                Declaration::FunctionDeclaration(f) => f.declare || f.body.is_none(),
                Declaration::ClassDeclaration(c) => c.declare,
            },
            Statement::ExportDefaultDeclaration(e) => match &e.declaration {
                ExportDefaultDeclarationKind::TSInterfaceDeclaration(_) => true,
                ExportDefaultDeclarationKind::FunctionDeclaration(f) => f.declare || f.body.is_none(),
                ExportDefaultDeclarationKind::ClassDeclaration(c) => c.declare,
                _ => false,
            },
            _ => false,
        })
    }

    /// The script as JavaScript: [blanks] then [writes] applied to the source.
    fn output(&self) -> String {
        let mut out = self.source.as_bytes().to_vec();
        for &(start, end) in &self.blanks {
            let (start, end) = (start as usize, (end as usize).min(out.len()));
            let mut i = start;
            while i < end {
                match out[i] {
                    b'\n' | b'\r' => i += 1,
                    // U+2028 and U+2029, line ends to JavaScript: kept, so lines count the same.
                    0xe2 if matches!(out.get(i + 1..i + 3), Some([0x80, 0xa8 | 0xa9])) => i += 3,
                    _ => {
                        out[i] = b' ';
                        i += 1;
                    }
                }
            }
        }
        for &(at, byte) in &self.writes {
            out[at as usize] = byte;
        }
        // Every byte changed was a whole character turned into spaces (blanks start and end where
        // characters do: at a node's edge, or at an ASCII character found next to one), and the
        // writes are ASCII over such spaces: still UTF-8.
        String::from_utf8(out).unwrap_or_default()
    }
}

/// Whether namespace [n] holds only types (and namespaces of types), so it makes no code. Looked
/// through without recursion: namespaces can nest as deep as a script is long.
fn namespace_holds_types_only(n: &TSNamespaceDeclaration<'_>) -> bool {
    let mut pending: Vec<&TSNamespaceDeclarationBody<'_>> = vec![&n.body];
    while let Some(body) = pending.pop() {
        let statements = match body {
            TSNamespaceDeclarationBody::TSNamespaceDeclaration(inner) => {
                if !inner.declare {
                    pending.push(&inner.body);
                }
                continue;
            }
            TSNamespaceDeclarationBody::TSModuleBlock(block) => &block.body,
        };
        for statement in statements {
            let declaration = match statement {
                Statement::ExportDeclaration(e) => match &e.declaration {
                    Declaration::TSNamespaceDeclaration(inner) => {
                        if !inner.declare {
                            pending.push(&inner.body);
                        }
                        continue;
                    }
                    other => Some(other),
                },
                Statement::TSNamespaceDeclaration(inner) => {
                    if !inner.declare {
                        pending.push(&inner.body);
                    }
                    continue;
                }
                _ => None,
            };
            let types_only = match (statement, declaration) {
                (_, Some(d)) => match d {
                    Declaration::TSTypeAliasDeclaration(_)
                    | Declaration::TSInterfaceDeclaration(_)
                    | Declaration::TSGlobalDeclaration(_)
                    | Declaration::TSExternalModuleDeclaration(_) => true,
                    Declaration::TSEnumDeclaration(e) => e.declare,
                    Declaration::TSImportEqualsDeclaration(d) => d.import_kind.is_type(),
                    Declaration::VariableDeclaration(v) => v.declare,
                    Declaration::FunctionDeclaration(f) => f.declare || f.body.is_none(),
                    Declaration::ClassDeclaration(c) => c.declare,
                    Declaration::TSNamespaceDeclaration(_) => true,
                },
                (Statement::TSTypeAliasDeclaration(_), _)
                | (Statement::TSInterfaceDeclaration(_), _)
                | (Statement::TSGlobalDeclaration(_), _)
                | (Statement::TSExternalModuleDeclaration(_), _)
                | (Statement::EmptyStatement(_), _) => true,
                (Statement::TSEnumDeclaration(e), _) => e.declare,
                (Statement::TSImportEqualsDeclaration(d), _) => d.import_kind.is_type(),
                (Statement::VariableDeclaration(v), _) => v.declare,
                (Statement::FunctionDeclaration(f), _) => f.declare || f.body.is_none(),
                (Statement::ClassDeclaration(c), _) => c.declare,
                (Statement::ExportNamedDeclaration(e), _) => e.export_kind.is_type(),
                _ => false,
            };
            if !types_only {
                return false;
            }
        }
    }
    true
}

impl<'a> Visit<'a> for Stripper<'_> {
    fn enter_node(&mut self, _kind: AstKind<'a>) {
        self.depth += 1;
    }

    fn leave_node(&mut self, _kind: AstKind<'a>) {
        self.depth -= 1;
    }

    fn visit_statement(&mut self, it: &Statement<'a>) {
        let span = it.span();
        if self.too_deep(span.start) {
            return;
        }
        match self.type_only(it) {
            // (Its `;` may end the statement before it, where that had none: not one of its own.)
            Ok(true) => self.blank_whole(span),
            Ok(false) => {
                if !matches!(it, Statement::EmptyStatement(_)) {
                    self.starts.push(span.start);
                }
                walk::walk_statement(self, it);
            }
            Err(why) => self.refuse(span.start, why),
        }
    }

    fn visit_expression(&mut self, it: &Expression<'a>) {
        if !self.too_deep(it.span().start) {
            walk::walk_expression(self, it);
        }
    }

    fn visit_binding_pattern(&mut self, it: &BindingPattern<'a>) {
        if !self.too_deep(it.span().start) {
            walk::walk_binding_pattern(self, it);
        }
    }

    fn visit_assignment_target(&mut self, it: &AssignmentTarget<'a>) {
        if !self.too_deep(it.span().start) {
            walk::walk_assignment_target(self, it);
        }
    }

    fn visit_assignment_target_maybe_default(&mut self, it: &AssignmentTargetMaybeDefault<'a>) {
        if !self.too_deep(it.span().start) {
            walk::walk_assignment_target_maybe_default(self, it);
        }
    }

    fn visit_simple_assignment_target(&mut self, it: &SimpleAssignmentTarget<'a>) {
        if !self.too_deep(it.span().start) {
            walk::walk_simple_assignment_target(self, it);
        }
    }

    fn visit_chain_element(&mut self, it: &ChainElement<'a>) {
        if !self.too_deep(it.span().start) {
            walk::walk_chain_element(self, it);
        }
    }

    fn visit_property_key(&mut self, it: &PropertyKey<'a>) {
        if !self.too_deep(it.span().start) {
            walk::walk_property_key(self, it);
        }
    }

    fn visit_class(&mut self, it: &Class<'a>) {
        if self.too_deep(it.span.start) {
            return;
        }
        // `abstract` before `class` (a class that is `declare` is blanked whole as a statement).
        if it.r#abstract {
            let bytes = self.bytes();
            let mut at = it.span.start;
            loop {
                at = skip_trivia(bytes, at);
                let word = word_at(bytes, at);
                if word != b"abstract" && word != b"declare" {
                    break;
                }
                self.blank(at, at + word.len() as u32);
                at += word.len() as u32;
            }
        }
        if let Some(last) = it.implements.last() {
            // From the end of what comes before `implements` to the end of its last name.
            let before = it
                .heritage
                .as_ref()
                .map(|h| h.type_arguments.as_ref().map_or(h.expression.span().end, |t| t.span.end))
                .or_else(|| it.type_parameters.as_ref().map(|t| t.span.end))
                .or_else(|| it.id.as_ref().map(|id| id.span.end))
                .unwrap_or_else(|| {
                    let bytes = self.bytes();
                    let class = skip_trivia(bytes, it.span.start);
                    if self.source.get(class as usize..class as usize + 5) == Some("class") { class + 5 } else { class }
                });
            self.blank(before, last.span.end);
        }
        walk::walk_class(self, it);
    }

    fn visit_ts_class_implements(&mut self, _it: &TSClassImplements<'a>) {}

    fn visit_class_element(&mut self, it: &ClassElement<'a>) {
        let span = it.span();
        if self.too_deep(span.start) {
            return;
        }
        let bytes = self.bytes();
        match it {
            ClassElement::TSIndexSignature(_) => return self.blank_whole(span),
            ClassElement::PropertyDefinition(p) => {
                if p.declare || p.r#type == PropertyDefinitionType::TSAbstractPropertyDefinition {
                    return self.blank_whole(span);
                }
                self.blank_modifiers(span.start, p.key.span().start);
                let end = key_end(bytes, &p.key);
                match &p.type_annotation {
                    Some(t) => self.blank(end, t.span.end),
                    None if p.optional => self.blank_char_after(end, b'?'),
                    None if p.definite => self.blank_char_after(end, b'!'),
                    None => {}
                }
            }
            ClassElement::MethodDefinition(m) => {
                if m.value.body.is_none() || m.r#type == MethodDefinitionType::TSAbstractMethodDefinition {
                    return self.blank_whole(span);
                }
                self.blank_modifiers(span.start, m.key.span().start);
                if m.optional {
                    self.blank_char_after(key_end(bytes, &m.key), b'?');
                }
            }
            ClassElement::AccessorProperty(a) => {
                if a.r#type == AccessorPropertyType::TSAbstractAccessorProperty {
                    return self.blank_whole(span);
                }
                self.blank_modifiers(span.start, a.key.span().start);
                let end = key_end(bytes, &a.key);
                match &a.type_annotation {
                    Some(t) => self.blank(end, t.span.end),
                    None if a.definite => self.blank_char_after(end, b'!'),
                    None => {}
                }
            }
            ClassElement::StaticBlock(_) => {}
        }
        self.starts.push(span.start);
        walk::walk_class_element(self, it);
    }

    fn visit_formal_parameter(&mut self, it: &FormalParameter<'a>) {
        if it.accessibility.is_some() || it.readonly || it.r#override {
            return self.refuse(it.span.start, PARAMETER_PROPERTY);
        }
        let end = it.pattern.span().end;
        match &it.type_annotation {
            Some(t) => self.blank(end, t.span.end),
            None if it.optional => self.blank_char_after(end, b'?'),
            None => {}
        }
        walk::walk_formal_parameter(self, it);
    }

    fn visit_variable_declarator(&mut self, it: &VariableDeclarator<'a>) {
        let end = it.id.span().end;
        match &it.type_annotation {
            Some(t) => self.blank(end, t.span.end),
            None if it.definite => self.blank_char_after(end, b'!'),
            None => {}
        }
        walk::walk_variable_declarator(self, it);
    }

    fn visit_arrow_function_expression(&mut self, it: &ArrowFunctionExpression<'a>) {
        // A return type over more than one line would leave a line end before `=>`, which
        // JavaScript does not allow: the `)` of the parameters moves to the type's last byte.
        if let Some(t) = &it.return_type {
            let text = &self.source[t.span.start as usize..t.span.end as usize];
            let close = it.params.span.end.saturating_sub(1);
            if text.contains(['\n', '\r', '\u{2028}', '\u{2029}'])
                && self.bytes().get(close as usize) == Some(&b')')
                && t.span.end > t.span.start
            {
                self.blank(close, close + 1);
                self.writes.push((t.span.end - 1, b')'));
            }
        }
        walk::walk_arrow_function_expression(self, it);
    }

    fn visit_ts_this_parameter(&mut self, it: &TSThisParameter<'a>) {
        self.blank_with_comma(it.span);
    }

    fn visit_ts_type_annotation(&mut self, it: &TSTypeAnnotation<'a>) {
        self.blank_span(it.span);
    }

    fn visit_ts_type_parameter_declaration(&mut self, it: &TSTypeParameterDeclaration<'a>) {
        self.blank_span(it.span);
    }

    fn visit_ts_type_parameter_instantiation(&mut self, it: &TSTypeParameterInstantiation<'a>) {
        self.blank_span(it.span);
    }

    // These five are walked here rather than by the default walk, which would
    // count them with enter_node and leave_node: each counts one level itself,
    // so a chain of them (x as T as T ...) is held to MAX_DEPTH as every other
    // part is, in a release build too, where frames are small enough that the
    // stack floor alone would let a chain of any length through.
    fn visit_ts_as_expression(&mut self, it: &TSAsExpression<'a>) {
        self.depth += 1;
        if !self.too_deep(it.span.start) {
            self.blank(it.expression.span().end, it.span.end);
            self.visit_expression(&it.expression);
        }
        self.depth -= 1;
    }

    fn visit_ts_satisfies_expression(&mut self, it: &TSSatisfiesExpression<'a>) {
        self.depth += 1;
        if !self.too_deep(it.span.start) {
            self.blank(it.expression.span().end, it.span.end);
            self.visit_expression(&it.expression);
        }
        self.depth -= 1;
    }

    fn visit_ts_non_null_expression(&mut self, it: &TSNonNullExpression<'a>) {
        self.depth += 1;
        if !self.too_deep(it.span.start) {
            self.blank(it.expression.span().end, it.span.end);
            self.visit_expression(&it.expression);
        }
        self.depth -= 1;
    }

    fn visit_ts_type_assertion(&mut self, it: &TSTypeAssertion<'a>) {
        self.depth += 1;
        if !self.too_deep(it.span.start) {
            self.blank(it.span.start, it.expression.span().start);
            self.visit_expression(&it.expression);
        }
        self.depth -= 1;
    }

    fn visit_ts_instantiation_expression(&mut self, it: &TSInstantiationExpression<'a>) {
        self.depth += 1;
        if self.too_deep(it.span.start) {
            self.depth -= 1;
            return;
        }
        self.blank_span(it.type_arguments.span);
        self.visit_expression(&it.expression);
        self.depth -= 1;
    }

    fn visit_decorator(&mut self, it: &Decorator<'a>) {
        self.refuse(it.span.start, DECORATOR);
    }

    fn visit_import_specifier(&mut self, it: &ImportSpecifier<'a>) {
        if it.import_kind.is_type() {
            self.blank_with_comma(it.span);
        }
    }

    fn visit_export_specifier(&mut self, it: &ExportSpecifier<'a>) {
        if it.export_kind.is_type() {
            self.blank_with_comma(it.span);
        }
    }
}

/// Where the JavaScript's statements and class members start, as its parser read them.
#[derive(Default)]
struct Starts {
    starts: Vec<u32>,
    depth: u32,
    too_deep: bool,
    floor: usize,
}

impl Starts {
    fn deeper(&mut self) -> bool {
        if self.depth > MAX_DEPTH || stack_address() < self.floor {
            self.too_deep = true;
        }
        !self.too_deep
    }
}

impl<'a> Visit<'a> for Starts {
    fn enter_node(&mut self, _kind: AstKind<'a>) {
        self.depth += 1;
    }

    fn leave_node(&mut self, _kind: AstKind<'a>) {
        self.depth -= 1;
    }

    fn visit_statement(&mut self, it: &Statement<'a>) {
        if self.deeper() {
            // Empty statements are left out on both sides: a blanked statement's `;` is one, or
            // ends the statement before it.
            if !matches!(it, Statement::EmptyStatement(_)) {
                self.starts.push(it.span().start);
            }
            walk::walk_statement(self, it);
        }
    }

    fn visit_class_element(&mut self, it: &ClassElement<'a>) {
        if self.deeper() {
            self.starts.push(it.span().start);
            walk::walk_class_element(self, it);
        }
    }

    fn visit_expression(&mut self, it: &Expression<'a>) {
        if self.deeper() {
            walk::walk_expression(self, it);
        }
    }

    fn visit_binding_pattern(&mut self, it: &BindingPattern<'a>) {
        if self.deeper() {
            walk::walk_binding_pattern(self, it);
        }
    }

    fn visit_assignment_target(&mut self, it: &AssignmentTarget<'a>) {
        if self.deeper() {
            walk::walk_assignment_target(self, it);
        }
    }

    fn visit_assignment_target_maybe_default(&mut self, it: &AssignmentTargetMaybeDefault<'a>) {
        if self.deeper() {
            walk::walk_assignment_target_maybe_default(self, it);
        }
    }

    fn visit_simple_assignment_target(&mut self, it: &SimpleAssignmentTarget<'a>) {
        if self.deeper() {
            walk::walk_simple_assignment_target(self, it);
        }
    }

    fn visit_chain_element(&mut self, it: &ChainElement<'a>) {
        if self.deeper() {
            walk::walk_chain_element(self, it);
        }
    }

    fn visit_property_key(&mut self, it: &PropertyKey<'a>) {
        if self.deeper() {
            walk::walk_property_key(self, it);
        }
    }
}
