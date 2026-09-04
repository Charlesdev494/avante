import { useEffect, useState } from "react";

import { supabase } from "@/integrations/supabase/client";

/**
 * "Esta pessoa é administradora?"
 *
 * Lê a própria linha em user_roles — a política de RLS da tabela só deixa cada
 * um ver o próprio papel, então isto não vaza quem mais é admin.
 *
 * Serve para MOSTRAR ou ESCONDER coisas na tela, e só. Quem de fato barra é o
 * banco: a função admin_medicos() recusa quem não for admin, mesmo que alguém
 * chame direto pela API. Esconder um botão nunca foi proteção.
 */
export function useIsAdmin() {
  const [isAdmin, setIsAdmin] = useState(false);
  const [loading, setLoading] = useState(true);

  useEffect(() => {
    let cancelado = false;
    (async () => {
      const { data: sessao } = await supabase.auth.getUser();
      if (!sessao.user) {
        if (!cancelado) setLoading(false);
        return;
      }
      const { data } = await supabase
        .from("user_roles")
        .select("role")
        .eq("user_id", sessao.user.id)
        .eq("role", "admin")
        .maybeSingle();
      if (!cancelado) {
        setIsAdmin(Boolean(data));
        setLoading(false);
      }
    })();
    return () => {
      cancelado = true;
    };
  }, []);

  return { isAdmin, loading };
}
