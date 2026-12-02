//! TypeScript's types taken out (typescript.rs): every construct, positions kept byte for byte,
//! what is refused and where, the limits, and TypeScript runs next to their JavaScript twins
//! (cargo test --features script).

use super::engine::Status;
use super::tests::{PRELUDE, run_in};
use super::typescript::{MAX_DEPTH, StripError, strip_types};
use super::{Language, MAX_SOURCE, OpenRequest, THREAD_STACK};

/// [marked] as a script and as the JavaScript it must become: `«...»` is TypeScript turned into
/// blanks, `‹...»` the same with a `;` at its start (a statement or member blanked whole). Line ends
/// stay; every other character becomes as many spaces as it has bytes.
fn case(marked: &str) -> (String, String) {
    let (mut ts, mut js) = (String::new(), String::new());
    let (mut inside, mut first) = (false, false);
    for c in marked.chars() {
        match c {
            '«' => (inside, first) = (true, false),
            '‹' => (inside, first) = (true, true),
            '»' => inside = false,
            _ => {
                ts.push(c);
                if !inside || matches!(c, '\n' | '\r' | '\u{2028}' | '\u{2029}') {
                    js.push(c);
                } else if first {
                    js.push(';');
                    js.push_str(&" ".repeat(c.len_utf8() - 1));
                    first = false;
                } else {
                    js.push_str(&" ".repeat(c.len_utf8()));
                }
            }
        }
    }
    (ts, js)
}

/// [marked]'s TypeScript becomes its JavaScript, exactly.
#[track_caller]
fn strips(marked: &str) {
    let (ts, js) = case(marked);
    match strip_types(&ts) {
        Ok(out) => {
            assert_eq!(out, js, "\n  from: {ts:?}");
            kept_in_place(&ts, &out);
        }
        Err(e) => panic!("{ts:?} was refused: {e:?}"),
    }
}

/// Every byte of [out] is [ts]'s at the same place, or a blank (or a `;` or `)` written over one);
/// every line end is where it was.
#[track_caller]
fn kept_in_place(ts: &str, out: &str) {
    assert_eq!(ts.len(), out.len(), "the length changed");
    for (i, (a, b)) in ts.bytes().zip(out.bytes()).enumerate() {
        if a == b'\n' || a == b'\r' {
            assert_eq!(a, b, "a line end moved at byte {i}");
        } else {
            assert!(a == b || matches!(b, b' ' | b';' | b')'), "byte {i}: {a:#x} became {b:#x}");
        }
    }
}

#[track_caller]
fn refused(ts: &str) -> StripError {
    match strip_types(ts) {
        Ok(out) => panic!("{ts:?} was taken as {out:?}"),
        Err(e) => e,
    }
}

/// [refused], on a thread with a run's stack (as the engine strips: on the run's own thread).
fn refused_on_a_run_thread(ts: String) -> StripError {
    std::thread::Builder::new()
        .stack_size(THREAD_STACK)
        .spawn(move || strip_types(&ts))
        .unwrap()
        .join()
        .expect("stripping never panics")
        .expect_err("refused")
}

#[test]
fn annotations_become_blanks() {
    strips(
        "let x«: number» = 1;\n\
         const y«: string[]» = ['a'];\n\
         function f(a«: number», b«?: string»)«: void» {}\n\
         const g = (a«: number»)«: number» => a * 2;\n\
         try {} catch (e«: unknown») {}\n\
         function h(...rest«: number[]») {}\n\
         const { a, b }«: { a: number; b: number }» = { a: 1, b: 2 };\n\
         function k(x«: number» = 1, y«?») {}\n\
         let later«!: number»;\n\
         let u«: 'x' | 'y'», v«: Record<string, Array<number>>»;",
    );
}

#[test]
fn interfaces_and_type_aliases_become_blank_statements() {
    strips(
        "‹interface A { x: number; y?: string }»\n\
         ‹type B = string | number;»\n\
         let c = 1;\n\
         ‹export type D = { e: B };»\n\
         ‹export interface F extends A {}»\n\
         ‹export default interface G {}»",
    );
}

#[test]
fn as_satisfies_non_null_and_assertions_become_blanks() {
    strips(
        "const a = (1« as number»);\n\
         const b = {}« satisfies object»;\n\
         const c = [1, 2]« as const»;\n\
         let e«: string | null» = 'x';\n\
         const f = e«!».length + e«!!».length;\n\
         const g = «<number>»(1 + 1);\n\
         const h = (e« as any»)«!».trim();\n\
         (e« as unknown») = 'y';",
    );
}

#[test]
fn generics_become_blanks() {
    strips(
        "function id«<T>»(x«: T»)«: T» { return x; }\n\
         const pair = «<A, B,>»(a«: A», b«: B») => [a, b];\n\
         const m = new Map«<string, number>»();\n\
         const n = id«<string>»('a');\n\
         const p = async «<T>»(x«: T») => x;\n\
         const idString = id«<string>»;\n\
         class Box«<T extends object = {}>» extends Array«<T>»« implements Iterable<T>, Other» {}\n\
         const tagged = String.raw«<never>»`x`;\n\
         const deep = id«<Map<string, Array<Set<number>>>>»(new Map());",
    );
}

#[test]
fn comparisons_are_not_generics() {
    for js in [
        "const a = 1, b = 2, c = 3;\nconst r = a < b > c;",
        "const a = 1, b = 2, c = 3;\nconst s = (a < b) > c;",
        "const a = 1, b = 2, c = 3;\nconst t = a < b && b > c;",
        "const a = 1, b = 2;\nconst u = a < b ? a : b > a;",
        "let i = 0;\nfor (let j = 0; j < 3 && i > -1; j++) i += j < 2 ? 1 : 0;",
    ] {
        assert_eq!(strip_types(js).as_deref(), Ok(js), "{js}");
    }
}

#[test]
fn a_generic_call_with_spaces_is_still_a_call() {
    // TypeScript reads `f < T > (x)` as f called with the type T, as `f<T>(x)`.
    strips("function f(x«: number») { return x; }\nconst r = f« < number >»(1);");
}

#[test]
fn declare_becomes_blank_statements() {
    strips(
        "‹declare const x: number;»\n\
         ‹declare function f(): void;»\n\
         ‹declare class C { m(): void }»\n\
         ‹declare module 'm' { export const a: number }»\n\
         ‹declare global { interface W { z: number } }»\n\
         ‹declare namespace N { const y: number }»\n\
         ‹declare enum E { A }»\n\
         ‹declare const enum K { B }»\n\
         ‹export declare let w: string;»\n\
         let z = 1;",
    );
}

#[test]
fn class_modifiers_and_members_of_types_become_blanks() {
    strips(
        "«abstract» class A {\n\
         \x20 «private» x = 1;\n\
         \x20 «public» static y = 2;\n\
         \x20 «protected readonly» z = 3;\n\
         \x20 «override» m() {}\n\
         \x20 ‹abstract n(): void;»\n\
         \x20 ‹[key: string]: unknown;»\n\
         \x20 o«?: number»;\n\
         \x20 p«!: string»;\n\
         \x20 ‹declare q: number;»\n\
         \x20 r«?»() {}\n\
         \x20 «public» constructor() {}\n\
         \x20 «private» static async *gen«<T>»()«: AsyncGenerator<T>» {}\n\
         \x20 «public» get size()«: number» { return 1; }\n\
         \x20 ['computed']«?: number»;\n\
         \x20 #own«: number» = 1;\n\
         \x20 readonly = 'a field named readonly';\n\
         \x20 ‹overloaded(a: string): void;»\n\
         \x20 overloaded(a«: any») {}\n\
         }",
    );
}

#[test]
fn this_parameters_become_blanks() {
    strips(
        "function f(«this: Window,» a«: number») {}\n\
         function g(«this: void») {}\n\
         const o = { m(«this: object,» b«: string») { return b; } };",
    );
}

#[test]
fn overloads_become_blank_statements() {
    strips(
        "‹function f(a: string): string;»\n\
         ‹function f(a: number): number;»\n\
         function f(a«: any») { return a; }\n\
         ‹export function g(): void;»\n\
         export function g() {}",
    );
}

#[test]
fn type_only_imports_and_exports_become_blanks() {
    strips(
        "‹import type { A } from 'a';»\n\
         import { «type B,» c } from 'c';\n\
         ‹export type { A };»\n\
         ‹export type * from 'x';»\n\
         ‹export type { Q } from 'q';»\n\
         export { c, «type B» };",
    );
}

#[test]
fn a_namespace_of_types_alone_becomes_a_blank_statement() {
    strips(
        "‹namespace T { export type A = string; export interface B {} }»\n\
         ‹namespace U.V { type C = 1; namespace W { interface X {} } }»\n\
         ‹module Old { export type Y = 1 }»\n\
         let x = 1;",
    );
}

#[test]
fn a_blank_statement_keeps_its_neighbours_apart() {
    // Without the `;` the array would index the 1 on the line before.
    strips("let a = 1\n‹type T = string»\n[1, 2].forEach((n) => n)");
    strips("let a = 1\n‹interface I {}»\n(function () {})()");
}

#[test]
fn an_arrow_return_type_over_several_lines_moves_its_parenthesis() {
    let ts = "const f = (a: number, b: number): Array<\n  number\n> => [a, b];";
    let js = format!("const f = (a{}, b{}{}{}\n{}\n) => [a, b];", " ".repeat(8), " ".repeat(8), " ", " ".repeat(8), " ".repeat(8));
    let out = strip_types(ts).unwrap();
    assert_eq!(out, js);
    kept_in_place(ts, &out);
}

#[test]
fn strings_regular_expressions_templates_and_comments_are_left_alone() {
    strips(
        "const s = 'a: number' + \"<T>(x)\";\n\
         const r = /<T>(x: number)/g;\n\
         const t = `${s}: string as any`;\n\
         // let x: number = s as any;\n\
         /* interface I {} */\n\
         let v«: /* a type */ number» = 1;",
    );
}

#[test]
fn positions_stay_byte_for_byte_with_characters_past_ascii() {
    // é is two bytes and 中 three: each becomes as many spaces, so every later byte stays put.
    strips("const s«: 'é' | '中'» = 'é';\nconst t«: Record<'中', number>» = { 中: 1 };\nlet z = s + t;");
    // A line separator inside a type stays a line end.
    strips("let u«: 'a\u{2028}b'» = 'x';\nlet w = u;");
    // Windows line ends.
    strips("let a«: number» = 1;\r\n‹type B = 1;»\r\nlet c«: B» = 1;\r\n");
}

#[test]
fn every_construct_together_keeps_its_lines() {
    let ts = "interface Host { id: string; name: string }\n\
              type Pick = (hosts: Host[]) => Host | undefined;\n\
              const first: Pick = <T extends Host>(hosts: T[]): T | undefined => hosts[0];\n\
              abstract class Base<T> implements Iterable<T> {\n\
              \x20 private items: T[] = [];\n\
              \x20 abstract name(): string;\n\
              \x20 *[Symbol.iterator](): Iterator<T> { yield* this.items; }\n\
              }\n\
              declare const extra: number;\n\
              export {};\n";
    let out = strip_types(ts).unwrap();
    kept_in_place(ts, &out);
    assert_eq!(out.lines().count(), ts.lines().count());
    assert!(!out.contains("Host") || out.contains("hosts"), "{out}");
}

// What TypeScript would have to write code for: refused, with where.

#[test]
fn an_enum_is_refused_at_its_line() {
    let e = refused("let a = 1;\nenum Color { Red, Green }\n");
    assert_eq!((e.line, e.column), (Some(2), Some(1)));
    assert!(e.message.contains("enum"), "{e:?}");
    let e = refused("const enum E { A }");
    assert_eq!(e.line, Some(1));
    let e = refused("export enum E { A }");
    assert!(e.message.contains("enum"), "{e:?}");
}

#[test]
fn a_namespace_with_code_is_refused() {
    let e = refused("let a = 1;\n\nnamespace N { export const x = 1; }");
    assert_eq!(e.line, Some(3));
    assert!(e.message.contains("namespace"), "{e:?}");
    let e = refused("namespace A.B { export function f() {} }");
    assert!(e.message.contains("namespace"), "{e:?}");
    let e = refused("namespace Outer { namespace Inner { let v = 1; } }");
    assert!(e.message.contains("namespace"), "{e:?}");
}

#[test]
fn parameter_properties_are_refused() {
    for ts in [
        "class P {\n  constructor(private x: number) {}\n}",
        "class P {\n  constructor(readonly x: number) {}\n}",
        "class P {\n  constructor(public x = 1) {}\n}",
        "class Q { x = 1 }\nclass P extends Q {\n  constructor(override x: number) { super(); }\n}",
    ] {
        let e = refused(ts);
        assert!(e.message.contains("constructor parameter"), "{ts}: {e:?}");
        assert!(e.line.unwrap() >= 2, "{ts}: {e:?}");
    }
}

#[test]
fn import_require_and_export_equals_are_refused() {
    let e = refused("import fs = require('fs');");
    assert!(e.message.contains("require"), "{e:?}");
    let e = refused("const x = 1;\nexport = x;");
    assert_eq!(e.line, Some(2));
    assert!(e.message.contains("export ="), "{e:?}");
    // A type-only one is a type.
    strips("‹import type T = require('t');»\nlet a = 1;");
}

#[test]
fn decorators_are_refused() {
    for ts in [
        "function dec(...a: unknown[]) {}\n@dec class A {}",
        "function dec(...a: unknown[]) {}\nclass A { @dec m() {} }",
        "function dec(...a: unknown[]) {}\nclass A { m(@dec x: number) {} }",
        "function dec(...a: unknown[]) {}\nclass A { @dec x = 1 }",
    ] {
        let e = refused(ts);
        assert!(e.message.contains("Decorators"), "{ts}: {e:?}");
        assert_eq!(e.line, Some(2), "{ts}");
    }
}

#[test]
fn jsx_is_refused() {
    let e = refused("const el = <div>hi</div>;");
    assert_eq!(e.line, Some(1));
    let e = refused("let a = 1;\nconst el = <img src=\"x\" />;");
    assert_eq!(e.line, Some(2));
}

#[test]
fn a_parse_error_says_its_line_and_column() {
    let e = refused("let a = 1;\nlet x: = 1;");
    assert_eq!((e.line, e.column), (Some(2), Some(8)), "{e:?}");
    let e = refused("function f(a: number {\n}");
    assert_eq!(e.line, Some(1), "{e:?}");
}

#[test]
fn a_line_that_would_run_on_from_a_type_is_refused() {
    // TypeScript ends the statement after `number` (a type cannot be called); blanked, JavaScript
    // would call the 1 with (2).
    let e = refused("let x = 1\nlet y = x as number\n(2)");
    assert_eq!(e.line, Some(3), "{e:?}");
    assert!(e.message.contains("semicolon"), "{e:?}");
    let e = refused("let x = [1]\nlet y = x as number[]\n[0].length");
    assert!(e.message.contains("semicolon"), "{e:?}");
    // With the semicolon it is fine.
    strips("let x = 1\nlet y = x« as number»;\n(2)");
}

#[test]
fn a_script_past_the_size_limit_is_refused() {
    let ts = format!("let a{} = 1;", " ".repeat(MAX_SOURCE));
    let e = refused(&ts);
    assert!(e.message.contains("bytes"), "{e:?}");
    assert_eq!(e.line, None);
}

#[test]
fn deep_nesting_is_refused_never_a_crash() {
    let n = 300_000;
    let cases = [
        format!("{}1{}", "(".repeat(n), ")".repeat(n)),
        format!("{}1{}", "[".repeat(n), "]".repeat(n)),
        format!("{}{}", "{".repeat(n), "}".repeat(n)),
        format!("{}a", "!".repeat(n)),
        format!("{}a", "-+".repeat(n / 2)),
        format!("{}a", "a+".repeat(n)),
        format!("{}a", "a=".repeat(n)),
        format!("{}a", "a?a:".repeat(n / 4)),
        format!("{}a", "x=>".repeat(n / 3)),
        format!("{}a", "new ".repeat(n / 4)),
        format!("{}a", "await ".repeat(n / 6)),
        format!("{};", "if(a)".repeat(n / 5)),
        format!("a{}", ".b".repeat(n / 2)),
        format!("a{}", "()".repeat(n / 2)),
        format!("let v: {}B{} = 1;", "A<".repeat(n / 2), ">".repeat(n / 2)),
        format!("let v: {}B = 1;", "keyof ".repeat(n / 6)),
        format!("let v: {}B{} = 1;", "(".repeat(n), ")".repeat(n)),
        format!("let v: {}B{} = 1;", "{a:".repeat(n / 3), "}".repeat(n / 3)),
        format!("let {}a{} = 1;", "[".repeat(n), "]".repeat(n)),
        format!("{}a{} = 1;", "[".repeat(n), "]".repeat(n)),
        format!("namespace {}a {{}}", "a.".repeat(n / 2)),
        format!("let v = `{}`;", "${`".repeat(n / 3)),
        format!("{}a", "x as ".repeat(n / 5)),
        format!("{}a", "<T>".repeat(n / 3)),
    ];
    for ts in cases {
        let head: String = ts.chars().take(12).collect();
        let e = refused_on_a_run_thread(ts);
        assert!(e.message.contains("nests too deeply"), "{head}...: {e:?}");
    }
}

#[test]
fn ordinary_nesting_is_fine() {
    // Far deeper than a script nests, well inside the limit.
    let depth = (MAX_DEPTH / 10) as usize;
    let ts = format!("const v«: number» = {}1{};", "(".repeat(depth), ")".repeat(depth));
    strips(&ts);
    let calls = format!("function f(x«: unknown») {{ return x; }}\nf({}1{});", "f(".repeat(depth / 2), ")".repeat(depth / 2));
    strips(&calls);
}

// Through the engine: the same results as the JavaScript twin.

fn run_ts(source: &str) -> super::tests::Ran {
    run_in(Language::TypeScript, source, PRELUDE, 10_000, |_, argument| Some((true, argument.to_string())), None)
}

fn run_js(source: &str) -> super::tests::Ran {
    run_in(Language::JavaScript, source, PRELUDE, 10_000, |_, argument| Some((true, argument.to_string())), None)
}

#[test]
fn a_typescript_script_runs_as_its_javascript_twin() {
    let ts = "interface Host { id: string; name: string }\n\
              const hosts: Host[] = [{ id: 'h1', name: 'web-01' }];\n\
              async function first<T extends Host>(list: T[]): Promise<T> {\n\
              \x20 return (await zest.echo(list[0])) as T;\n\
              }\n\
              const h = await first(hosts)!;\n\
              console.log(`got ${h.name satisfies string}`);\n\
              [h.id, h.name, 1 < 2, (3 as number) > 2]";
    let js = "\n\
              const hosts = [{ id: 'h1', name: 'web-01' }];\n\
              async function first(list) {\n\
              \x20 return (await zest.echo(list[0]));\n\
              }\n\
              const h = await first(hosts);\n\
              console.log(`got ${h.name}`);\n\
              [h.id, h.name, 1 < 2, (3) > 2]";
    let (t, j) = (run_ts(ts), run_js(js));
    assert_eq!(t.result.status, Status::Ok, "{:?}", t.result.error);
    assert_eq!(t.result.value, j.result.value);
    assert_eq!(t.result.value.as_deref(), Some(r#"["h1","web-01",true,true]"#));
    let names = |r: &super::tests::Ran| r.calls.iter().map(|c| (c.1.clone(), c.2.clone())).collect::<Vec<_>>();
    assert_eq!(names(&t), names(&j));
    assert_eq!(t.output, j.output);
    assert_eq!(t.output, vec!["got web-01".to_string()]);
}

#[test]
fn a_typescript_error_points_at_its_own_line_and_column() {
    let ts = "type Port = number;\n\
              interface Opts {\n\
              \x20 port: Port;\n\
              }\n\
              const o: Opts = { port: 22 };\n\
              \x20   throw new Error(`no ${o.port as Port}`);";
    let r = run_ts(ts);
    assert_eq!(r.result.status, Status::Error);
    let e = r.result.error.unwrap();
    assert_eq!(e.message, "no 22");
    // Where its JavaScript twin, written on the same lines, says it is.
    let twin = run_js("\n\n\n\nconst o = { port: 22 };\n    throw new Error(`no ${o.port}`);");
    let t = twin.result.error.unwrap();
    assert_eq!(e.line, Some(6), "{e:?}");
    assert_eq!((e.line, e.column), (t.line, t.column), "{e:?} against {t:?}");
    assert!(e.stack.unwrap().contains("script.ts:6"));
    // And a throw before the types on its line.
    let r = run_ts("let a = 1;\nnull!.x as number;");
    let e = r.result.error.unwrap();
    assert_eq!(e.name, "TypeError");
    let twin = run_js("let a = 1;\nnull .x          ;");
    assert_eq!((e.line, e.column), (twin.result.error.as_ref().unwrap().line, twin.result.error.as_ref().unwrap().column));
    // A comparison that TypeScript reads as one runs as one.
    let r = run_ts("const a = 1, b = 2, c = 0;\na < b > c");
    assert_eq!(r.result.value.as_deref(), Some("true"));
}

#[test]
fn a_typescript_syntax_error_or_refusal_ends_the_run_saying_where() {
    let r = run_ts("let a = 1;\nlet x: = 1;");
    assert_eq!(r.result.status, Status::Error);
    let e = r.result.error.unwrap();
    assert_eq!(e.name, "SyntaxError");
    assert_eq!((e.line, e.column), (Some(2), Some(8)));
    assert!(r.calls.is_empty());

    let r = run_ts("await zest.echo(1);\nenum E { A }");
    assert_eq!(r.result.status, Status::Error);
    let e = r.result.error.unwrap();
    assert_eq!(e.line, Some(2));
    // Nothing of it ran: not even the call before the enum.
    assert!(r.calls.is_empty());
}

#[test]
fn javascript_stays_javascript() {
    let r = run_js("let x: number = 1;");
    assert_eq!(r.result.status, Status::Error);
    assert_eq!(r.result.error.unwrap().name, "SyntaxError");
    // The recorder's JavaScript is TypeScript too.
    let both = "// zest-api: 1\nconst [web] = await zest.echo([{ id: 'w' }]);\nweb.id";
    assert_eq!(run_ts(both).result.value, run_js(both).result.value);
}

#[test]
fn a_request_says_its_language_or_is_javascript() {
    let r: OpenRequest = serde_json::from_str(r#"{"source":"1","timeout_ms":5}"#).unwrap();
    assert_eq!(r.language, Language::JavaScript);
    let r: OpenRequest = serde_json::from_str(r#"{"source":"1","language":"typescript","timeout_ms":5}"#).unwrap();
    assert_eq!(r.language, Language::TypeScript);
    let r: OpenRequest = serde_json::from_str(r#"{"source":"1","language":"javascript","timeout_ms":5}"#).unwrap();
    assert_eq!(r.language, Language::JavaScript);
    assert!(serde_json::from_str::<OpenRequest>(r#"{"source":"1","language":"python","timeout_ms":5}"#).is_err());
}
