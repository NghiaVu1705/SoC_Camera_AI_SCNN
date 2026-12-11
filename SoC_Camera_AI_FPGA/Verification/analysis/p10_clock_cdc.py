"""Check the actual P10 50-MHz neural clock wiring and its two-stage reset release."""
from pathlib import Path
import re
import mem_style_lint as vf

def require(condition, detail):
    if not condition:
        raise ValueError(detail)

def only(items, detail):
    found = list(items)
    require(len(found) == 1, detail)
    return found[0]

def signal(expr, name):
    return expr == ("id", name)

def literal(expr, value):
    return expr[0] == "n" and expr[2] == value

def bit(expr, name, index):
    return expr[0] == "ix" and signal(expr[1], name) and literal(expr[2], index)

def wiring(design, instance, expected):
    for port, net in expected.items():
        require(design.conn_expr(instance, port) == ("id", net), f"{instance.path}.{port} must connect to {net}")

def child(parent, name):
    return only((i for i in parent.children if i.item.iname == name), f"missing or duplicate {name}")

def assignments(design, parent):
    rows = []
    for item, scope, _env in parent.leaves:
        if isinstance(item, vf.IAlways):
            design.walk_assigns(item.body, scope, [], lambda st, sc, guards: rows.append((item, st, guards)))
    return rows

def reset_branch_clears(design, instance, lhs, cond):
    rows = [(block, st) for block, st, guards in assignments(design,instance)
            if signal(st.lhs,lhs) and guards and guards[0][0]=="then" and vf.ast_text(guards[0][1])==cond]
    require(len(rows)==1 and literal(rows[0][1].rhs,0) and not rows[0][1].blocking and
            rows[0][0].edges()[0]==("pos",("id","clk")), f"{instance.path}.{lhs} is not reset by {cond}")

def check_owner_reset(design):
    island=child(design.root,"u_isl")
    wiring(design,island,{"clk":"neural_clk","rst_n":"neural_rst_n"})
    engine=child(island,"u_eng")
    wiring(design,engine,{"clk":"clk","rst_n":"neu_rst_eng_n"})
    for name in ("neu_rst_eng_n","neu_rst_per_n"):
        rows=[(b,st,g) for b,st,g in assignments(design,island) if signal(st.lhs,name)]
        require(len(rows)==2 and rows[0][0] is rows[1][0] and
                rows[0][0].events==[("pos",("id","clk")),("neg",("id","rst_n"))] and
                all(g and vf.ast_text(g[0][1])=="!rst_n" and
                    literal(st.rhs,0 if g[0][0]=="then" else 1) and not st.blocking for b,st,g in rows),
                "engine-island reset replica changed: "+name)
    # Elaboration represents the eight identical loop bodies symbolically.
    reset_branch_clears(design,engine,"dp_rst_rep_q","!rst_n")
    aliases = [a for a, _scope, _env in engine.leaves if isinstance(a,vf.IAssign)
               and vf.lhs_bases(a.lhs)==["dp_rst_rep"]]
    require(len(aliases)==1 and vf.ast_text(aliases[0].lhs)=="dp_rst_rep[dr_i]" and
            signal(aliases[0].rhs,"dp_rst_rep_q"),"missing reset replica-to-bus connection")
    init=only((d for d in engine.mod.all_decl_list if d.name=="dp_rst_rep"),
              "missing datapath reset replica bus")
    require(vf.decl_width(init,engine.env)==8, "unexpected datapath reset replica width")
    domain=child(engine,"u_nd")
    require(bit(design.conn_expr(domain,"rst_n"),"dp_rst_rep",4) and
            signal(design.conn_expr(domain,"clk"),"clk"), "numeric owner is not on engine reset replica 4")
    reset_branch_clears(design,domain,"owner_valid_q","!rst_n")
    reset_branch_clears(design,domain,"armed_q","!rst_n")
    if engine.mod.lookup((),"owner_pending_q") is not None:
        reset_branch_clears(design,engine,"owner_pending_q","(!dp_rst_rep[4] || guard_any_nd_q)")
    for slot in (i for i in island.children if i.item.iname=="u_input_slots"):
        require(vf.ast_text(design.conn_expr(slot,"rst_n"))=="(neu_rst_eng_n && neu_rst_per_n)",
                "private input owner reset bypasses an engine-island replica")

def configure(design, src):
    clkgen = only((i for i in design.root.children if i.path == "u_clk_rst"), "missing clock generator")
    require(clkgen.env.get("ENGINE_MHZ") == 50, "this top CDC profile requires elaborated ENGINE_MHZ=50")
    shared = clkgen.mod.name == "eits_p10_clk_rst"
    require(shared or clkgen.mod.name == "eits_clk_rst", "unknown clock generator")
    wiring(design, clkgen, {"neural_clk":"neural_clk", "neural_rst_n":"neural_rst_n", "ae_ahb_clk":"ae_ahb_clk",
                           "ae_ddr_clk":"ae_ddr_clk", "clk50":"clk"})
    root = "ae_ahb_clk" if shared else "neu_c1"
    pll, port = ("u_pll_ae350", 2) if shared else ("u_pll_neural", 1)
    require(design.clock_root(clkgen, (), ("id","neural_clk")) == ("gen","u_clk_rst."+root),
            "selected clock does not match the elaborated D1 variant")
    clkpll = only((i for i in clkgen.children if i.item.iname == pll), "PLL instance missing")
    require(dict(clkpll.item.conns).get("clkout"+str(port)) == ("id",root), "incorrect physical PLL output")
    sdc=(Path(src)/"constraints/eits_soc_p10.sdc").read_text().splitlines()
    cmd=only((l for l in sdc if re.match(r"^\s*create_generated_clock\s+-name\s+neural_clk\b",l)),
             "expected one neural_clk SDC declaration")
    require("{u_clk_rst/"+pll+"/u_pll/PLL_inst/CLKOUT"+str(port)+"}" in cmd and
            "-divide_by 1 -multiply_by 1" in cmd,"SDC PLL pin/ratio differs from source")
    reset_conditions = []
    blocks = []
    for a,scope,_env in clkgen.leaves:
        if isinstance(a,vf.IAlways) and ("neg",("id","neu_rst_async_n")) in a.events:
            blocks.append(a)
        if isinstance(a,vf.IAssign) and signal(a.lhs,"neu_rst_async_n"):
            reset_conditions.append(vf.ast_text(a.rhs))
    block = only(blocks, "expected exactly one asynchronous neural reset receiver")
    require(block.events == [("pos",("id","neural_clk")),("neg",("id","neu_rst_async_n"))],
            "neural reset-release chain uses the wrong clock/reset/polarity")
    stmt=block.body
    if isinstance(stmt,vf.SBlock) and len(stmt.stmts)==1: stmt=stmt.stmts[0]
    require(isinstance(stmt,vf.SIf) and stmt.cond==("u","!",("id","neu_rst_async_n")), "reset test changed")
    z,n=stmt.t,stmt.e
    require(isinstance(z,vf.SAssign) and isinstance(n,vf.SAssign) and not z.blocking and not n.blocking and
            signal(z.lhs,"neu_rs") and signal(n.lhs,"neu_rs") and literal(z.rhs,0),"wrong reset assignment")
    require(n.rhs[0]=="cat" and len(n.rhs[1])==2 and bit(n.rhs[1][0],"neu_rs",0) and
            n.rhs[1][1][:3]==("n",1,1),"must release by shifting one through both flops")
    nreg=design.node_of(clkgen,(),"neu_rs")
    require(nreg is not None and design.node_width(nreg)==2,"expected two neural reset flops")
    drivers=design.assign_alias.get((id(clkgen),((),"neural_rst_n")),[])
    require(len(drivers)==1 and bit(drivers[0][0],"neu_rs",1), "neural_rst_n bypasses final reset stage")
    shift_writes=[(b,st) for b,st,_ in assignments(design,clkgen)
                  if "neu_rs" in vf.lhs_bases(st.lhs) or "neural_rst_n" in vf.lhs_bases(st.lhs)]
    require(len(shift_writes)==2 and all(b is block for b,_ in shift_writes),
            "additional procedural driver of neural reset")
    for a,_,_ in clkgen.leaves:
        if isinstance(a,vf.IAssign):
            require("neu_rs" not in vf.lhs_bases(a.lhs),"additional continuous driver of reset chain")
            if "neu_rs" in vf.ast_ids(a.rhs): require(signal(a.lhs,"neural_rst_n"), "unqualified reset tap")
        if isinstance(a,vf.IInst):
            require(not any("neu_rs" in vf.ast_ids(x) for _,x in a.conns if x),"unqualified child reset tap")
    check_owner_reset(design)
    cond=only(reset_conditions,"expected one raw neural reset source")
    require(cond==("((rst_ok & neu_lock_sh[2]) & ((ENGINE_MHZ != 50) || ae_lock_sh[2]))" if shared
                    else "(rst_ok & neu_lock_sh[2])"),"raw neural reset does not qualify the required PLL lock(s)")
    # Only the *actual* source is assigned a clock name. EXTS is merged only on
    # the shared branch and only when the package vendor macro and both ports agree.
    if shared:
        cpu=only((i for i in design.root.children if i.item.iname=="u_ae350"),"missing AE350")
        c=dict(cpu.item.conns)
        require(cpu.item.mtype=="RiscV_AE350_SOC_Top" and signal(c.get("AHB_CLK"),"ae_ahb_clk") and
                signal(c.get("EXTS_HCLK"),"exts_hclk"),"invalid AE350 clock connections")
        vendor=(Path(src)/"ip_gowin/ae350_soc_product_fpg676/riscv_ae350_soc.v").read_text()
        vendor=re.sub(r"/\*.*?\*/|//[^\n]*","",vendor,flags=re.S)
        mod=only(re.findall(r"(?ms)^\s*module\s+RiscV_AE350_SOC_Top\b(.*?)^\s*endmodule",vendor),
                 "missing product AE350 module")
        require(re.findall(r"\bassign\s+EXTS_HCLK\s*=\s*([^;]*?)\s*;",mod)==["AHB_CLK"],
                "vendor EXTS_HCLK is not its AHB clock")
        design.clock_map["exts_hclk"]="neural_clk"
    design.clock_map["u_clk_rst."+root]="neural_clk"
    design.checked_neural_reset=(clkgen,block)
    return f"{clkgen.mod.name} ENGINE_MHZ=50 {pll}.clkout{port} -> {root} -> neural_clk; reset via neu_rs[1]"
