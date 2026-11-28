import { Component, lazy, Suspense } from 'react';
import { BrowserRouter, Routes, Route, Navigate } from 'react-router-dom';
import { SettingsProvider } from './context/SettingsContext';
import { CartProvider } from './context/CartContext';
import { CustomerProvider } from './context/CustomerContext';
import Home from './pages/Home';
import CustomerLogin from './pages/CustomerLogin';
import CustomerDashboard from './pages/CustomerDashboard';
import LegalPage from './pages/LegalPage';

const CHUNK_RELOAD_KEY = 'kushi_chunk_reload';

function lazyWithRetry(importer) {
  return lazy(() =>
    importer()
      .then((mod) => {
        try {
          sessionStorage.removeItem(CHUNK_RELOAD_KEY);
        } catch {
          // ignore storage errors
        }
        return mod;
      })
      .catch((err) => {
        const msg = String(err?.message || '');
        const isChunkError =
          err?.name === 'ChunkLoadError' ||
          /Failed to fetch dynamically imported module|error loading dynamically imported module|Importing a module script failed|ChunkLoadError/i.test(
            msg
          );

        let alreadyReloaded = false;
        try {
          alreadyReloaded = sessionStorage.getItem(CHUNK_RELOAD_KEY) === '1';
        } catch {
          alreadyReloaded = true;
        }

        if (isChunkError && !alreadyReloaded) {
          try {
            sessionStorage.setItem(CHUNK_RELOAD_KEY, '1');
          } catch {
            // ignore storage errors
          }
          window.location.reload();
          return new Promise(() => {});
        }

        throw err;
      })
  );
}

const OrderSuccess = lazyWithRetry(() => import('./pages/OrderSuccess'));
const Track = lazyWithRetry(() => import('./pages/Track'));
const AdminLogin = lazyWithRetry(() => import('./pages/AdminLogin'));
const Admin = lazyWithRetry(() => import('./pages/Admin'));

function RouteFallback() {
  return (
    <div
      style={{
        minHeight: '100vh',
        display: 'flex',
        alignItems: 'center',
        justifyContent: 'center',
        background: 'linear-gradient(135deg, #FBFDF9 0%, #EEF6FD 52%, #DCEEFB 100%)',
        color: '#092554',
        fontFamily: 'var(--font-heading, system-ui, sans-serif)',
        fontWeight: 700,
        fontSize: '0.95rem'
      }}
    >
      Loading Kushi Dairy...
    </div>
  );
}

class RouteErrorBoundary extends Component {
  constructor(props) {
    super(props);
    this.state = { hasError: false };
  }

  static getDerivedStateFromError() {
    return { hasError: true };
  }

  render() {
    if (this.state.hasError) {
      return (
        <div className="status-page-shell">
          <div className="status-card">
            <h1 className="status-title">Something went wrong</h1>
            <p className="status-subtitle">
              We couldn&apos;t load this page. Please reload to get the latest version.
            </p>
            <button
              type="button"
              className="btn-primary"
              style={{ height: '44px', padding: '0 24px' }}
              onClick={() => window.location.reload()}
            >
              Reload Page
            </button>
          </div>
        </div>
      );
    }
    return this.props.children;
  }
}

export default function App() {
  return (
    <SettingsProvider>
      <CustomerProvider>
        <CartProvider>
          <BrowserRouter>
            <RouteErrorBoundary>
              <Suspense fallback={<RouteFallback />}>
                <Routes>
                  <Route path="/" element={<Home />} />
                  <Route path="/login" element={<CustomerLogin />} />
                  <Route path="/dashboard" element={<CustomerDashboard />} />
                  <Route path="/order-success" element={<OrderSuccess />} />
                  <Route path="/track" element={<Track />} />
                  <Route path="/terms" element={<LegalPage type="terms" />} />
                  <Route path="/privacy" element={<LegalPage type="privacy" />} />
                  <Route
                    path="/refund-policy"
                    element={<LegalPage type="refund" />}
                  />
                  <Route
                    path="/shipping-policy"
                    element={<LegalPage type="shipping" />}
                  />
                  <Route path="/admin-login" element={<AdminLogin />} />
                  <Route path="/admin" element={<Admin />} />
                  <Route path="*" element={<Navigate to="/" replace />} />
                </Routes>
              </Suspense>
            </RouteErrorBoundary>
          </BrowserRouter>
        </CartProvider>
      </CustomerProvider>
    </SettingsProvider>
  );
}
