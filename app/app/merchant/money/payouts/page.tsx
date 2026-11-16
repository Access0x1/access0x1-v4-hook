import { MerchantTools } from "../../../../components/merchant-tools";
import { PageHead } from "../../../../components/kit/page-head";
import { WalletSignIn } from "../../../../components/wallet-sign-in";
import { currentUser } from "../../../../lib/auth";
import { merchantId } from "../../../../lib/chain";

export const metadata = { title: "Payouts" };
export const dynamic = "force-dynamic";

// PAYOUTS: register, read, claim (the code and wallet doors). Sign in with Ethereum is here and optional, and last: the least used.
export default async function Payouts() {
  const user = await currentUser();
  const id = merchantId();
  return (
    <>
      <PageHead
        title="Payouts"
        lead="Register as a merchant, see what you are owed and claim it. Every transaction is one of the four calls in the calls table, shown here in full before your wallet is asked."
      />
      <MerchantTools configuredMerchant={id?.toString() ?? ""} />
      <details className="panel">
        <summary>
          <h2>Sign in (optional)</h2>
        </summary>
        <p>Sign in with your wallet so your own pages know which wallet you are. This template uses it for nothing else.</p>
        {user ? (
          <form method="post" action="/api/auth/logout">
            <p>
              Signed in as <code>{user.sub}</code>.
            </p>
            <button type="submit">Sign out</button>
          </form>
        ) : (
          <WalletSignIn />
        )}
      </details>
    </>
  );
}
