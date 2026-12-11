"""Exact-math tool worker for the PC2 gateway.

Runs as a separate short-lived process (python -I tools_worker.py), reads one JSON request
{"name": ..., "arguments": {...}} on stdin and prints one JSON result on stdout.

Safety: user/model supplied expressions are NEVER passed to eval/exec/sympify. They are parsed
with Python's ast module, checked against a whitelist (numbers, + - * / ** %, calls to a fixed
list of math functions, plain variable names), and converted node by node into SymPy objects.
Attribute access, subscripts, strings, lambdas, comprehensions, imports and dunder names are
rejected. Size limits guard against huge powers/factorials; the parent kills the process on timeout.
"""
import ast
import json
import math
import re
import sys

import sympy as sp

MAX_EXPR = 2000
MAX_OUT = 4000
MAX_POW = 100000
MAX_FACT = 20000

NAME_RE = re.compile(r"^[A-Za-z][A-Za-z0-9_]{0,15}$")

CONSTS = {"pi": sp.pi, "E": sp.E, "e": sp.E, "I": sp.I, "oo": sp.oo, "inf": sp.oo, "true": sp.true, "false": sp.false}


def _powmod(a, b, m):
    return sp.Integer(pow(int(a), int(b), int(m)))


def _ln(x):
    return sp.log(x)


def _log(x, b=None):
    return sp.log(x) if b is None else sp.log(x, b)


FUNCS = {
    # elementary
    "sin": sp.sin, "cos": sp.cos, "tan": sp.tan, "cot": sp.cot, "sec": sp.sec, "csc": sp.csc,
    "asin": sp.asin, "acos": sp.acos, "atan": sp.atan, "atan2": sp.atan2,
    "arcsin": sp.asin, "arccos": sp.acos, "arctan": sp.atan,
    "sinh": sp.sinh, "cosh": sp.cosh, "tanh": sp.tanh, "asinh": sp.asinh, "acosh": sp.acosh, "atanh": sp.atanh,
    "exp": sp.exp, "log": _log, "ln": _ln, "log10": lambda x: sp.log(x, 10), "log2": lambda x: sp.log(x, 2),
    "sqrt": sp.sqrt, "cbrt": sp.cbrt, "root": sp.root, "abs": sp.Abs, "Abs": sp.Abs, "sign": sp.sign,
    "floor": sp.floor, "ceiling": sp.ceiling, "ceil": sp.ceiling, "re": sp.re, "im": sp.im,
    "conjugate": sp.conjugate, "arg": sp.arg, "Max": sp.Max, "Min": sp.Min, "max": sp.Max, "min": sp.Min,
    # combinatorics / number theory
    "factorial": sp.factorial, "binomial": sp.binomial, "C": sp.binomial, "gamma": sp.gamma,
    "gcd": sp.gcd, "lcm": sp.lcm, "mod": sp.Mod, "Mod": sp.Mod, "powmod": _powmod,
    "isprime": lambda n: sp.true if sp.isprime(int(n)) else sp.false,
    "nextprime": lambda n: sp.Integer(sp.nextprime(int(n))),
    "prevprime": lambda n: sp.Integer(sp.prevprime(int(n))),
    "prime": lambda n: sp.Integer(sp.prime(int(n))),
    "totient": sp.totient, "mod_inverse": lambda a, m: sp.Integer(sp.mod_inverse(int(a), int(m))),
    "divisor_count": sp.divisor_count, "divisor_sigma": sp.divisor_sigma,
    "fibonacci": sp.fibonacci, "harmonic": sp.harmonic, "Rational": sp.Rational, "frac": sp.Rational,
}

BINOPS = {
    ast.Add: lambda a, b: a + b, ast.Sub: lambda a, b: a - b, ast.Mult: lambda a, b: a * b,
    ast.Div: lambda a, b: a / b, ast.Mod: lambda a, b: sp.Mod(a, b), ast.FloorDiv: lambda a, b: sp.floor(a / b),
}


class Rejected(ValueError):
    pass


def _num(v):
    if isinstance(v, bool):
        raise Rejected("booleans are not allowed")
    if isinstance(v, int):
        return sp.Integer(v)
    if isinstance(v, float):
        return sp.Float(repr(v), 30)
    if isinstance(v, complex):
        return sp.Float(v.real) + sp.I * sp.Float(v.imag)
    raise Rejected("only numbers are allowed as constants")


def _conv(node, symbols):
    if isinstance(node, ast.Expression):
        return _conv(node.body, symbols)
    if isinstance(node, ast.Constant):
        return _num(node.value)
    if isinstance(node, ast.Name):
        n = node.id
        if n in CONSTS:
            return CONSTS[n]
        if not NAME_RE.match(n) or n.startswith("_"):
            raise Rejected(f"bad name: {n}")
        if n not in symbols:
            symbols[n] = sp.Symbol(n)
        return symbols[n]
    if isinstance(node, ast.UnaryOp) and isinstance(node.op, (ast.UAdd, ast.USub)):
        v = _conv(node.operand, symbols)
        return v if isinstance(node.op, ast.UAdd) else -v
    if isinstance(node, ast.BinOp):
        a = _conv(node.left, symbols)
        b = _conv(node.right, symbols)
        if isinstance(node.op, ast.Pow):
            if b.is_number and b.is_real and abs(float(b)) > MAX_POW:
                raise Rejected("exponent too large")
            return a ** b
        if type(node.op) in BINOPS:
            return BINOPS[type(node.op)](a, b)
        raise Rejected("operator not allowed")
    if isinstance(node, ast.Call):
        if not isinstance(node.func, ast.Name) or node.func.id not in FUNCS or node.keywords:
            raise Rejected("function not allowed: " + (getattr(node.func, "id", "?")))
        args = [_conv(a, symbols) for a in node.args]
        if node.func.id == "factorial" and args and args[0].is_number and float(args[0]) > MAX_FACT:
            raise Rejected("factorial argument too large")
        return FUNCS[node.func.id](*args)
    if isinstance(node, ast.Compare) and len(node.ops) == 1 and isinstance(node.ops[0], ast.Eq):
        return sp.Eq(_conv(node.left, symbols), _conv(node.comparators[0], symbols))
    raise Rejected(f"syntax not allowed: {type(node).__name__}")


def parse(text, symbols):
    if not isinstance(text, str):
        text = str(text)
    if len(text) > MAX_EXPR:
        raise Rejected("expression too long")
    t = text.strip().replace("^", "**").replace("×", "*").replace("÷", "/").replace("−", "-")
    t = re.sub(r"(?<![<>=!])=(?!=)", "==", t)  # a = b  -> equation
    tree = ast.parse(t, mode="eval")
    return _conv(tree, symbols)


def as_equation(e):
    return e.lhs - e.rhs if isinstance(e, sp.Equality) else e


def num(v, digits=30):
    try:
        n = sp.N(v, digits)
        return str(n)
    except Exception:
        return None


def fmt(v, digits=30):
    out = {"exact": str(v)}
    n = num(v, digits)
    if n is not None and n != out["exact"]:
        out["numeric"] = n
    return out


def sym(name, symbols):
    if not name:
        free = sorted(symbols.values(), key=lambda s: s.name)
        if len(free) != 1:
            raise Rejected("specify the variable")
        return free[0]
    if not NAME_RE.match(name):
        raise Rejected("bad variable name")
    return symbols.setdefault(name, sp.Symbol(name))


def tool_calculate(a):
    s = {}
    v = parse(a["expression"], s)
    digits = max(5, min(int(a.get("digits", 30)), 200))
    v2 = sp.simplify(v) if len(str(v)) < 400 else v
    return fmt(v2, digits)


def tool_solve(a):
    s = {}
    eqs = a["equations"]
    if isinstance(eqs, str):
        eqs = [e for e in re.split(r"[;\n]", eqs) if e.strip()]
    exprs = [as_equation(parse(e, s)) for e in eqs][:10]
    vars_ = a.get("variables") or []
    if isinstance(vars_, str):
        vars_ = [v.strip() for v in vars_.split(",") if v.strip()]
    vs = [sym(v, s) for v in vars_] if vars_ else sorted(s.values(), key=lambda x: x.name)
    domain = a.get("domain", "complex")
    if domain == "real":
        vs = [sp.Symbol(v.name, real=True) for v in vs]
        exprs = [e.subs({sp.Symbol(v.name): v for v in vs}) for e in exprs]
    sol = sp.solve(exprs, vs, dict=True)
    res = []
    for d in sol[:50]:
        res.append({str(k): fmt(v) for k, v in d.items()})
    return {"solutions": res, "count": len(sol)}


def tool_differentiate(a):
    s = {}
    v = parse(a["expression"], s)
    x = sym(a.get("variable"), s)
    n = max(1, min(int(a.get("order", 1)), 20))
    return fmt(sp.simplify(sp.diff(v, x, n)))


def tool_integrate(a):
    s = {}
    v = parse(a["expression"], s)
    x = sym(a.get("variable"), s)
    lo, hi = a.get("lower"), a.get("upper")
    if lo is not None and hi is not None:
        L, H = parse(str(lo), s), parse(str(hi), s)
        r = sp.integrate(v, (x, L, H))
        if r.has(sp.Integral):
            return {"exact": None, "numeric": str(sp.N(sp.Integral(v, (x, L, H)), 30)), "note": "no closed form; numeric value"}
        return fmt(r)
    r = sp.integrate(v, x)
    return {"antiderivative": str(r), "note": "plus a constant"}


def tool_limit(a):
    s = {}
    v = parse(a["expression"], s)
    x = sym(a.get("variable"), s)
    p = parse(str(a.get("point", "0")), s)
    d = a.get("direction", "+-")
    return fmt(sp.limit(v, x, p, d if d in ("+", "-", "+-") else "+-"))


def tool_summation(a):
    s = {}
    v = parse(a["expression"], s)
    k = sym(a.get("variable"), s)
    lo, hi = parse(str(a["lower"]), s), parse(str(a["upper"]), s)
    return fmt(sp.simplify(sp.summation(v, (k, lo, hi))))


def tool_transform(a):
    s = {}
    v = parse(a["expression"], s)
    op = a.get("operation", "simplify")
    f = {"simplify": sp.simplify, "factor": sp.factor, "expand": sp.expand, "together": sp.together,
         "apart": sp.apart, "trigsimp": sp.trigsimp, "cancel": sp.cancel}.get(op)
    if not f:
        raise Rejected("unknown operation")
    return {"result": str(f(v))}


TOOLS = {"calculate": tool_calculate, "solve": tool_solve, "differentiate": tool_differentiate,
         "integrate": tool_integrate, "limit": tool_limit, "summation": tool_summation, "transform": tool_transform}


def main():
    try:
        req = json.loads(sys.stdin.buffer.read().decode("utf-8-sig") or "{}")
        name, args = req.get("name"), req.get("arguments") or {}
        if isinstance(args, str):
            args = json.loads(args)
        if name not in TOOLS:
            raise Rejected(f"unknown tool {name}")
        out = TOOLS[name](args)
        res = {"ok": True, "result": out}
    except Rejected as e:
        res = {"ok": False, "error": f"rejected: {e}"}
    except SyntaxError as e:
        res = {"ok": False, "error": f"syntax error: {e.msg}. Use Python-like syntax, e.g. log(26)/log(2026), x**2-4=0"}
    except Exception as e:  # noqa: BLE001 - report any math failure back to the model
        res = {"ok": False, "error": f"{type(e).__name__}: {e}"[:500]}
    s = json.dumps(res, ensure_ascii=False)
    if len(s) > MAX_OUT:
        s = json.dumps({"ok": res.get("ok"), "truncated": True, "result": s[:MAX_OUT]}, ensure_ascii=False)
    sys.stdout.buffer.write(s.encode("utf-8"))


if __name__ == "__main__":
    main()
