import { useQuery, useQueryClient } from "@tanstack/react-query";
import { useState } from "react";
import { toast } from "sonner";
import { Plus, Trash2, Check, X } from "lucide-react";
import { supabase } from "@/integrations/supabase/client";
import { usePrefs } from "@/lib/prefs";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Badge } from "@/components/ui/badge";
import { Dialog, DialogContent, DialogHeader, DialogTitle } from "@/components/ui/dialog";
import { MediaImage, ImagePicker } from "./MediaImage";
import { purchasesQuery } from "@/lib/store-queries";
import { canCompletePurchase, cartTotal, storeClosed } from "@/lib/booking";
import { ShoppingCart, Minus } from "lucide-react";

type P = { id?: string; name: string; description: string | null; price: number; stock: number; image_url: string | null };

export function ShopTab({ staff }: { staff: boolean }) {
  const { t, lang } = usePrefs();
  const qc = useQueryClient();
  const products = useQuery({ queryKey: ["products"], queryFn: async () => (await supabase.from("products").select("*").order("name")).data ?? [] });
  const actor = useQuery({ queryKey: ["shop-actor"], queryFn: async () => {
    const { data, error } = await supabase.auth.getUser();
    if (error) throw error;
    return data.user?.id ?? null;
  } });
  const avail = useQuery({ queryKey: ["shop-availability"], queryFn: async () => { const { data, error } = await supabase.rpc("shop_availability"); if (error) throw error; return new Map((data ?? []).map((r) => [r.product_id, r.available])); } });
  const cart = useQuery({ queryKey: ["cart"], queryFn: async () => { const { data, error } = await supabase.from("cart_items").select("*, products(name, price)"); if (error) throw error; return data ?? []; } });
  const orders = useQuery(purchasesQuery);
  const closed = storeClosed();
  const [edit, setEdit] = useState<P | null>(null);

  const dir = lang === "ar" ? "rtl" : "ltr";
  const refresh = () => { qc.invalidateQueries({ queryKey: ["products"] }); ["purchases", "cart", "shop-availability", "overview"].forEach((k) => qc.invalidateQueries({ queryKey: [k] })); };
  const err = (m: string) => toast.error(m.includes("STORE_FRIDAY") ? t("fridayClosed") : m.includes("NOT_ENOUGH_STOCK") ? t("notEnoughStock") : m);
  async function setQty(productId: string, qty: number) {
    const { data: u } = await supabase.auth.getUser();
    const { error } = qty <= 0 ? await supabase.from("cart_items").delete().eq("product_id", productId).eq("user_id", u.user!.id)
      : await supabase.from("cart_items").upsert({ user_id: u.user!.id, product_id: productId, quantity: qty }, { onConflict: "user_id,product_id" });
    if (error) err(error.message); refresh();
  }
  async function checkout() {
    const { error } = await supabase.rpc("checkout_cart", {});
    if (error) { err(error.message); return; }
    toast.success(t("orderSent")); refresh();
  }

  async function save(e: React.FormEvent) {
    e.preventDefault(); if (!edit) return;
    const { id, ...row } = edit;
    const { error } = id ? await supabase.from("products").update(row).eq("id", id) : await supabase.from("products").insert(row);
    if (error) { toast.error(error.message); return; }
    toast.success(t("added")); setEdit(null); refresh();
  }
  async function del(id: string) {
    const { error } = await supabase.from("products").delete().eq("id", id);
    if (error) toast.error(error.message); else toast.success(t("deleted")); refresh();
  }
  async function decide(id: string, complete: boolean) {
    const { error } = await supabase.rpc("decide_purchase", { _order: id, _complete: complete });
    if (error) { err(error.message); return; }
    refresh();
  }
  const st = { pending: t("pending"), completed: t("completed"), cancelled: t("cancelled") } as Record<string, string>;

  return (
    <div className="mt-4 space-y-8">
      {staff && <Button className="gap-1" onClick={() => setEdit({ name: "", description: "", price: 0, stock: 1, image_url: null })}><Plus className="h-4 w-4" />{t("newProduct")}</Button>}
      {closed && <p className="rounded-xl border border-destructive/40 bg-destructive/10 p-3 text-center text-sm font-bold text-destructive">{t("fridayClosed")}</p>}
      <section className="rounded-xl border bg-card p-4 shadow-soft">
        <h2 className="mb-3 flex items-center gap-2 font-display text-xl font-bold"><ShoppingCart className="h-5 w-5 text-primary" />{t("cart")}</h2>
        {(cart.data ?? []).length === 0 ? <p className="text-muted-foreground">{t("emptyCart")}</p> : (
          <div className="space-y-2">
            {(cart.data ?? []).map((c) => (
              <div key={c.product_id} className="grid grid-cols-[minmax(0,1fr)_auto] items-center gap-2">
                <p className="min-w-0 truncate">{c.products?.name} · {Number(c.products?.price ?? 0)} {t("currency")}</p>
                <div className="flex shrink-0 items-center gap-1">
                  <Button size="icon" variant="outline" aria-label="-" onClick={() => setQty(c.product_id, c.quantity - 1)}><Minus className="h-4 w-4" /></Button>
                  <span className="w-8 text-center font-bold">{c.quantity}</span>
                  <Button size="icon" variant="outline" aria-label="+" disabled={c.quantity >= (avail.data?.get(c.product_id) ?? 0)} onClick={() => setQty(c.product_id, c.quantity + 1)}><Plus className="h-4 w-4" /></Button>
                  <Button size="icon" variant="ghost" aria-label={t("del")} onClick={() => setQty(c.product_id, 0)}><Trash2 className="h-4 w-4" /></Button>
                </div>
              </div>
            ))}
            <div className="flex flex-wrap items-center justify-between gap-2 border-t pt-3">
              <p className="font-bold">{t("total")}: {cartTotal((cart.data ?? []).map((c) => ({ quantity: c.quantity, price: Number(c.products?.price ?? 0) })))} {t("currency")}</p>
              <Button disabled={closed} onClick={checkout}>{t("checkout")}</Button>
            </div>
            <p className="text-xs text-muted-foreground">{t("cash")}</p>
          </div>
        )}
      </section>
      {(products.data ?? []).length === 0 && <p className="py-6 text-center text-muted-foreground">{t("noItems")}</p>}
      <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-3">
        {(products.data ?? []).map((p) => (
          <div key={p.id} className="overflow-hidden rounded-xl border bg-card shadow-soft">
            <MediaImage path={p.image_url} alt={p.name} className="h-40 w-full" />
            <div className="space-y-2 p-4">
              <div className="flex items-start justify-between gap-2">
                <h3 className="font-display text-lg font-bold">{p.name}</h3>
                <span className="font-bold text-primary">{Number(p.price)} {t("currency")}</span>
              </div>
              {p.description && <p className="text-sm text-muted-foreground">{p.description}</p>}
              <div className="flex items-center gap-2">
                {(() => { const av = avail.data?.get(p.id) ?? p.stock; return <Badge variant={av > 0 ? "secondary" : "destructive"}>{av > 0 ? `${av} ${t("stock")}` : t("soldOut")}</Badge>; })()}
                <div className="flex-1" />
                {staff && <Button size="sm" variant="ghost" onClick={() => setEdit({ id: p.id, name: p.name, description: p.description, price: Number(p.price), stock: p.stock, image_url: p.image_url })}>✎</Button>}
                {staff && <Button size="icon" variant="ghost" aria-label={t("del")} onClick={() => del(p.id)}><Trash2 className="h-4 w-4" /></Button>}
                {(avail.data?.get(p.id) ?? p.stock) > 0 && !closed && <Button size="sm" className="gap-1" onClick={() => { const c = cart.data?.find((x) => x.product_id === p.id); setQty(p.id, (c?.quantity ?? 0) + 1); }}><ShoppingCart className="h-4 w-4" />{t("addToCart")}</Button>}
              </div>
            </div>
          </div>
        ))}
      </div>

      <section>
        <h2 className="mb-3 font-display text-xl font-bold">{staff ? t("orders") : t("myOrders")}</h2>
        {(orders.data ?? []).length === 0 ? <p className="text-muted-foreground">{t("noRequests")}</p> : (
          <div className="space-y-2">
            {(orders.data ?? []).map((o) => (
              <div key={o.id} className="flex flex-wrap items-center gap-3 rounded-xl border bg-card p-4">
                <div className="flex-1">
                  <p className="font-bold">{t("orderNumber")} {o.id.slice(0, 6).toUpperCase()} · {t("total")}: {Number(o.total)} {t("currency")}</p>
                  <p className="text-sm">{o.purchase_order_lines.map((l) => `${l.product_name} × ${l.quantity}`).join("، ")}</p>
                  <p className="text-xs text-muted-foreground">{staff && `${o.who} · `}{new Date(o.created_at).toLocaleDateString(lang === "ar" ? "ar-EG" : "en-GB")}</p>
                </div>
                <Badge variant={o.status === "cancelled" ? "destructive" : o.status === "completed" ? "default" : "outline"}>{st[o.status] ?? o.status}</Badge>
                {o.status === "pending" && (
                  <div className="flex gap-1">
                    {staff && <Button size="sm" className="gap-1" disabled={closed || !actor.isSuccess || !canCompletePurchase(o.user_id, actor.data)} onClick={() => decide(o.id, true)}><Check className="h-4 w-4" />{t("complete")}</Button>}
                    <Button size="sm" variant="outline" className="gap-1" onClick={() => decide(o.id, false)}><X className="h-4 w-4" />{t("cancel")}</Button>
                  </div>
                )}
              </div>
            ))}
          </div>
        )}
      </section>

      <Dialog open={!!edit} onOpenChange={(o) => !o && setEdit(null)}>
        <DialogContent dir={dir}>
          <DialogHeader><DialogTitle>{t("newProduct")}</DialogTitle></DialogHeader>
          {edit && <form onSubmit={save} className="space-y-3">
            <ImagePicker value={edit.image_url} folder="products" onChange={(p) => setEdit({ ...edit, image_url: p })} />
            <div className="space-y-1"><Label>{t("name")}</Label><Input required value={edit.name} onChange={(e) => setEdit({ ...edit, name: e.target.value })} /></div>
            <div className="space-y-1"><Label>{t("description")}</Label><Input value={edit.description ?? ""} onChange={(e) => setEdit({ ...edit, description: e.target.value })} /></div>
            <div className="grid grid-cols-2 gap-2">
              <div className="space-y-1"><Label>{t("price")}</Label><Input type="number" min={0} step="0.5" value={edit.price} onChange={(e) => setEdit({ ...edit, price: Number(e.target.value) })} /></div>
              <div className="space-y-1"><Label>{t("stock")}</Label><Input type="number" min={0} value={edit.stock} onChange={(e) => setEdit({ ...edit, stock: Number(e.target.value) })} /></div>
            </div>
            <Button type="submit" className="w-full">{t("save")}</Button>
          </form>}
        </DialogContent>
      </Dialog>

    </div>
  );
}
