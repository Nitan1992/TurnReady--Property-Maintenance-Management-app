import React from 'react';
import { AuthProvider } from './src/context/AuthContext';
import { LangProvider } from './src/context/LangContext';
import RootNavigator from './src/navigation/RootNavigator';

export default function App() {
  return (
    <AuthProvider>
      <LangProvider>
        <RootNavigator />
      </LangProvider>
    </AuthProvider>
  );
}
